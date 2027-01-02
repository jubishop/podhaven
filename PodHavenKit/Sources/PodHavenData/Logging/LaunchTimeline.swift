// Copyright Justin Bishop, 2026

import Darwin
public import FactoryKit
public import Foundation
import Logging
import PodHavenKit

extension Container {
  public var launchProcess: Factory<LaunchProcess> {
    Factory(self) { LaunchProcess.current() }.scope(.cached)
  }

  public var launchTimeline: Factory<LaunchTimeline> {
    Factory(self) { LaunchTimeline() }.scope(.cached)
  }
}

public struct LaunchProcess: Sendable {
  let pid: Int32
  public let start: Date?
  public let prewarmed: Bool

  public init(pid: Int32, start: Date?, prewarmed: Bool) {
    self.pid = pid
    self.start = start
    self.prewarmed = prewarmed
  }

  static func current() -> LaunchProcess {
    let pid = getpid()
    let prewarmed = ProcessInfo.processInfo.environment["ActivePrewarm"] == "1"
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var info = unsafe kinfo_proc()
    var size = unsafe MemoryLayout<kinfo_proc>.stride
    guard unsafe sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0
    else { return LaunchProcess(pid: pid, start: nil, prewarmed: prewarmed) }
    let start = unsafe info.kp_proc.p_starttime
    return LaunchProcess(
      pid: pid,
      start: Date(
        timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
      ),
      prewarmed: prewarmed
    )
  }
}

// Each launch's milestones and background executions live in shared mapped
// pages, which the kernel keeps after a watchdog's SIGKILL, so recording one
// costs no write, encoding, or queue hop. A later launch matches milestones to
// a MetricKit crash by pid, and executions to an exit summary by its period.
public struct LaunchTimeline: Sendable {
  public enum BackgroundExecutionKind: UInt32, Sendable {
    case uiApplication = 1
    case bgTaskScheduler = 2

    var name: String {
      switch self {
      case .uiApplication: "uiApplication"
      case .bgTaskScheduler: "bgTaskScheduler"
      }
    }
  }

  public enum BackgroundExecutionEvent: Sendable {
    case began
    case expired
    case ended
  }

  public enum Milestone: String, CaseIterable, Sendable {
    case didFinishLaunching
    case loggingStarted
    case logsOpened
    case logsFlushed
    case sentryStarted
    case databaseOpened
    case databaseMigrated
    case backgroundTasksRegistered
    case audioConfigured
    case bootstrapReturned
    case firstScenePhase
    case firstScenePhaseHandled
    case siriCatalogPublicationStarted
    case siriCatalogPublicationFinished
  }

  // Enough launches to span a MetricKit reporting day and its next-day delivery.
  package static let capacity = 64
  static let fileBytes = 4096
  package static let executionCapacity = 16
  private static let reportedLaunchLimit = 8
  private static let headerLimit = 2048
  private static let milestoneSlots = 64
  private static let maximumFieldLength = 64
  private static let fileExtension = "launch"
  private static let log = Log.as(LogSubsystem.App.launchTimeline)

  // Each execution slot holds its name, kind, held and expiration counts, and
  // its latest begin, expiration, and end times; a zero kind marks a free slot.
  private static let executionsOffset = headerLimit + milestoneSlots * MemoryLayout<Double>.stride
  private static let executionBytes = 80
  private static let executionNameBytes = 40
  private static let kindOffset = 40
  private static let heldOffset = 44
  private static let expirationsOffset = 48
  private static let beganOffset = 56
  private static let expiredOffset = 64
  private static let endedOffset = 72
  private static let droppedExecutionsOffset = executionsOffset + executionCapacity * executionBytes

  private struct Header: Codable {
    let pid: Int32
    let processStart: Double?
    let prewarmed: Bool
    let sessionID: String
    let version: String
    let buildNumber: String
    let gitCommitHash: String
    let milestones: [String]
  }

  private struct Execution {
    let name: String
    let kind: BackgroundExecutionKind
    let held: Int32
    let expirations: Int32
    let began: Double
    let expired: Double
    let ended: Double
  }

  private struct Launch {
    let header: Header
    let marks: [(milestone: String, time: Double)]
    let executions: [Execution]
    let droppedExecutions: Int32

    var start: Date? {
      guard let processStart = header.processStart else { return nil }
      return Date(timeIntervalSince1970: processStart)
    }

    // Seconds since 1970 of every recorded instant, the process start included.
    var times: [Double] {
      var times = marks.map(\.time)
      if let processStart = header.processStart { times.append(processStart) }
      for execution in executions {
        times += [execution.began, execution.expired, execution.ended].filter { $0 > 0 }
      }
      return times
    }
  }

  private enum TimelineError: Error {
    case headerTooLarge(Int)
    case invalidRecord
  }

  private let directory: URL
  private let fileName: String?
  private let mapping: ThreadSafe<Mapping?>
  private let dateProvider: any DateProviding

  fileprivate init() {
    let process = Container.shared.launchProcess()
    let dateProvider = Container.shared.dateProvider()
    let directory = AppInfo.documentsDirectory
      .appendingPathComponent("launch-timelines", isDirectory: true)
    self.dateProvider = dateProvider
    self.directory = directory
    let millis = String(Int64((process.start ?? dateProvider.now).timeIntervalSince1970 * 1_000))
    let fileName =
      String(repeating: "0", count: max(0, 15 - millis.count)) + millis
      + "-\(process.pid).\(Self.fileExtension)"
    let header = Header(
      pid: process.pid,
      processStart: process.start?.timeIntervalSince1970,
      prewarmed: process.prewarmed,
      sessionID: FileLogHandler.sessionID,
      version: AppInfo.version,
      buildNumber: AppInfo.buildNumber,
      gitCommitHash: AppInfo.gitCommitHash,
      milestones: Milestone.allCases.map(\.rawValue)
    )
    let mapping: Mapping?
    do {
      mapping = try Self.create(directory.appendingPathComponent(fileName), header: header)
    } catch {
      Self.log.caughtError("Could not create this launch's timeline", error)
      mapping = nil
    }
    self.fileName = mapping == nil ? nil : fileName
    self.mapping = ThreadSafe(mapping)
  }

  public func record(_ milestone: Milestone) {
    record(milestone, at: dateProvider.now)
  }

  public func record(_ milestone: Milestone, at time: Date) {
    guard let index = Milestone.allCases.firstIndex(of: milestone), index < Self.milestoneSlots
    else { return }
    let offset = Self.headerLimit + index * MemoryLayout<Double>.stride
    let seconds = time.timeIntervalSince1970
    mapping { mapping in
      guard let mapping, mapping.load(Double.self, at: offset) == 0 else { return }
      mapping.store(seconds, at: offset)
    }
  }

  // Counts what an execution holds, so a launch iOS killed for an assertion
  // timeout still names, from its last state, the execution it was holding.
  public func record(
    _ event: BackgroundExecutionEvent,
    of name: String,
    kind: BackgroundExecutionKind
  ) {
    let seconds = dateProvider.now.timeIntervalSince1970
    let nameBytes = Array(name.utf8.prefix(Self.executionNameBytes))
    mapping { mapping in
      guard let mapping else { return }
      guard let slot = Self.executionSlot(in: mapping, named: nameBytes, kind: kind) else {
        let dropped = mapping.load(Int32.self, at: Self.droppedExecutionsOffset)
        mapping.store(dropped &+ 1, at: Self.droppedExecutionsOffset)
        return
      }
      let held = mapping.load(Int32.self, at: slot + Self.heldOffset)
      switch event {
      case .began:
        mapping.store(held &+ 1, at: slot + Self.heldOffset)
        mapping.store(seconds, at: slot + Self.beganOffset)
      case .expired:
        let expirations = mapping.load(Int32.self, at: slot + Self.expirationsOffset)
        mapping.store(expirations &+ 1, at: slot + Self.expirationsOffset)
        mapping.store(seconds, at: slot + Self.expiredOffset)
      case .ended:
        mapping.store(max(held - 1, 0), at: slot + Self.heldOffset)
        mapping.store(seconds, at: slot + Self.endedOffset)
      }
    }
  }

  // The latest retained earlier launch with the crashed pid that started by the
  // diagnostic's end, so a pid reused after a reboot or the crash isn't matched.
  public func crashContext(pid: Int32?, endingBy end: Date) -> [String: Any] {
    guard let pid else { return ["attribution": "missing_pid"] }
    let launches: [Launch]
    let unreadable: Int
    do {
      (launches, unreadable) = try retainedLaunches()
    } catch {
      Self.log.caughtError("Could not list retained launch timelines", error)
      return ["attribution": "unavailable", "pid": pid]
    }
    let candidates = launches.filter { launch in
      launch.header.pid == pid && (launch.start ?? .distantPast) <= end
    }
    guard
      let launch = candidates.max(by: {
        ($0.start ?? .distantPast) < ($1.start ?? .distantPast)
      })
    else {
      return [
        "attribution": "not_retained",
        "pid": pid,
        "retainedLaunches": launches.count,
        "unreadableLaunches": unreadable,
      ]
    }

    var context: [String: Any] = [
      "attribution": "pid_match",
      "pid": pid,
      "prewarmed": launch.header.prewarmed,
      "sessionID": Self.bounded(launch.header.sessionID),
      "appVersion": Self.bounded(launch.header.version),
      "appBuild": Self.bounded(launch.header.buildNumber),
      "gitCommitHash": Self.bounded(launch.header.gitCommitHash),
      "retainedLaunches": launches.count,
      "unreadableLaunches": unreadable,
      "lastMilestone": launch.marks.last?.milestone ?? "none",
    ]
    // Sentry returns fractional context numbers as strings, so offsets are whole milliseconds.
    if let origin = launch.header.processStart ?? launch.marks.first?.time {
      context["origin"] = launch.header.processStart == nil ? "firstMilestone" : "processStart"
      context["originTimestamp"] = Self.timestamp(origin)
      context["millisecondsAfterOrigin"] = Dictionary(
        launch.marks.map { ($0.milestone, Int((($0.time - origin) * 1_000).rounded())) },
        uniquingKeysWith: { first, _ in first }
      )
    }
    return context
  }

  // The retained earlier launches active during a MetricKit reporting period
  // that exited holding a background execution or saw one expire, newest first.
  // Retention only drops the oldest launches, so a retained launch that started
  // by the period's start means every launch in the period was retained.
  public func backgroundExecutionContext(from start: Date, to end: Date) -> [String: Any] {
    let launches: [Launch]
    let unreadable: Int
    do {
      (launches, unreadable) = try retainedLaunches()
    } catch {
      Self.log.caughtError("Could not list retained launch timelines", error)
      return ["coverage": "unavailable"]
    }
    var context: [String: Any] = [
      "retainedLaunches": launches.count,
      "unreadableLaunches": unreadable,
    ]
    let firstTimes = launches.compactMap { $0.times.min() }
    guard let oldest = firstTimes.min() else {
      context["coverage"] = "none"
      return context
    }
    context["coverage"] = oldest <= start.timeIntervalSince1970 ? "complete" : "partial"
    context["oldestRetainedLaunch"] = Self.timestamp(oldest)

    let inPeriod = launches.filter { launch in
      let times = launch.times
      guard let first = times.min(), let last = times.max() else { return false }
      return first <= end.timeIntervalSince1970 && last >= start.timeIntervalSince1970
    }
    let reported = inPeriod.filter { launch in
      launch.droppedExecutions > 0
        || launch.executions.contains { $0.held > 0 || $0.expirations > 0 }
    }
    context["launchesInPeriod"] = inPeriod.count
    context["launchesWithExecutions"] = reported.count
    context["launches"] = reported.reversed().prefix(Self.reportedLaunchLimit)
      .map { launch in
        var entry: [String: Any] = [
          "sessionID": Self.bounded(launch.header.sessionID),
          "appBuild": Self.bounded(launch.header.buildNumber),
          "gitCommitHash": Self.bounded(launch.header.gitCommitHash),
          "lastActivity": Self.timestamp(launch.times.max() ?? 0),
          "executions": launch.executions.sorted { $0.name < $1.name }.map(Self.entry),
        ]
        if let processStart = launch.header.processStart {
          entry["processStart"] = Self.timestamp(processStart)
        }
        if launch.droppedExecutions > 0 {
          entry["droppedExecutions"] = Int(launch.droppedExecutions)
        }
        return entry
      }
    return context
  }

  private func retainedLaunches() throws -> (launches: [Launch], unreadable: Int) {
    let urls = try Self.records(in: directory).filter { $0.lastPathComponent != fileName }
    var launches: [Launch] = []
    var unreadable = 0
    for url in urls {
      do {
        launches.append(try Self.launch(from: Data(contentsOf: url)))
      } catch {
        unreadable += 1
        Self.log.caughtError("Could not read launch timeline \(url.lastPathComponent)", error)
      }
    }
    return (launches, unreadable)
  }

  private static func entry(_ execution: Execution) -> [String: Any] {
    var entry: [String: Any] = [
      "name": execution.name,
      "kind": execution.kind.name,
      "heldAtExit": Int(execution.held),
      "expirations": Int(execution.expirations),
    ]
    for (key, time) in [
      ("lastBegan", execution.began), ("lastExpired", execution.expired),
      ("lastEnded", execution.ended),
    ] where time > 0 {
      entry[key] = timestamp(time)
    }
    return entry
  }

  private static func timestamp(_ seconds: Double) -> String {
    Date(timeIntervalSince1970: seconds).ISO8601Format(.init(includingFractionalSeconds: true))
  }

  // MARK: - Records

  private static func create(_ url: URL, header: Header) throws -> Mapping {
    let directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try prune(directory, keeping: capacity - 1)
    let encoded = try JSONEncoder().encode(header)
    guard encoded.count <= headerLimit - 8 else {
      throw TimelineError.headerTooLarge(encoded.count)
    }
    let mapping = try Mapping(url: url)
    unsafe mapping.memory.storeBytes(of: UInt64(encoded.count), as: UInt64.self)
    unsafe encoded.withUnsafeBytes { bytes in
      if let base = bytes.baseAddress {
        unsafe mapping.memory.advanced(by: 8).copyMemory(from: base, byteCount: bytes.count)
      }
    }
    return mapping
  }

  private static func records(in directory: URL) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == fileExtension }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  private static func prune(_ directory: URL, keeping count: Int) throws {
    let records = try records(in: directory)
    for url in records.prefix(max(0, records.count - count)) {
      try FileManager.default.removeItem(at: url)
    }
  }

  private static func launch(from data: Data) throws -> Launch {
    guard data.count == fileBytes else { throw TimelineError.invalidRecord }
    let length = Int(unsafe data.withUnsafeBytes { unsafe $0.loadUnaligned(as: UInt64.self) })
    guard (1...headerLimit - 8).contains(length) else { throw TimelineError.invalidRecord }
    let header = try JSONDecoder().decode(Header.self, from: data.subdata(in: 8..<8 + length))
    let marks = header.milestones.prefix(milestoneSlots).enumerated()
      .compactMap { index, milestone -> (milestone: String, time: Double)? in
        let time = load(
          Double.self,
          at: headerLimit + index * MemoryLayout<Double>.stride,
          in: data
        )
        guard time > 0 else { return nil }
        return (bounded(milestone), time)
      }
      .sorted { $0.time < $1.time }
    let executions = (0..<executionCapacity)
      .compactMap { index -> Execution? in
        let slot = executionsOffset + index * executionBytes
        guard
          let kind = BackgroundExecutionKind(
            rawValue: load(UInt32.self, at: slot + kindOffset, in: data)
          )
        else { return nil }
        let nameBytes = data.subdata(in: slot..<slot + executionNameBytes).prefix { $0 != 0 }
        return Execution(
          name: String(decoding: nameBytes, as: UTF8.self),
          kind: kind,
          held: load(Int32.self, at: slot + heldOffset, in: data),
          expirations: load(Int32.self, at: slot + expirationsOffset, in: data),
          began: load(Double.self, at: slot + beganOffset, in: data),
          expired: load(Double.self, at: slot + expiredOffset, in: data),
          ended: load(Double.self, at: slot + endedOffset, in: data)
        )
      }
    return Launch(
      header: header,
      marks: marks,
      executions: executions,
      droppedExecutions: load(Int32.self, at: droppedExecutionsOffset, in: data)
    )
  }

  private static func load<T: BitwiseCopyable>(_ type: T.Type, at offset: Int, in data: Data) -> T {
    unsafe data.withUnsafeBytes { unsafe $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
  }

  // The slot already recording this execution, or else the first free slot,
  // claimed for it; nil once every slot records another execution.
  private static func executionSlot(
    in mapping: Mapping,
    named name: [UInt8],
    kind: BackgroundExecutionKind
  ) -> Int? {
    for index in 0..<executionCapacity {
      let slot = executionsOffset + index * executionBytes
      let slotKind = mapping.load(UInt32.self, at: slot + kindOffset)
      if slotKind == 0 {
        for (offset, byte) in name.enumerated() {
          mapping.store(byte, at: slot + offset)
        }
        mapping.store(kind.rawValue, at: slot + kindOffset)
        return slot
      }
      guard slotKind == kind.rawValue else { continue }
      let matches = (0..<executionNameBytes)
        .allSatisfy { offset in
          mapping.load(UInt8.self, at: slot + offset) == (offset < name.count ? name[offset] : 0)
        }
      if matches { return slot }
    }
    return nil
  }

  private static func bounded(_ value: String) -> String {
    String(value.prefix(maximumFieldLength))
  }

  // MARK: - Mapping

  @safe private final class Mapping {
    let memory: UnsafeMutableRawPointer

    init(url: URL) throws {
      let descriptor = unsafe open(url.path, O_RDWR | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR)
      guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      defer {
        if close(descriptor) != 0 {
          LaunchTimeline.log.error("Could not close launch timeline descriptor: errno \(errno)")
        }
      }
      guard ftruncate(descriptor, off_t(LaunchTimeline.fileBytes)) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      guard
        let mapping = unsafe mmap(
          nil,
          LaunchTimeline.fileBytes,
          PROT_READ | PROT_WRITE,
          MAP_SHARED,
          descriptor,
          0
        ),
        unsafe mapping != MAP_FAILED
      else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      unsafe memory = unsafe mapping
    }

    func load<T: BitwiseCopyable>(_ type: T.Type, at offset: Int) -> T {
      unsafe memory.load(fromByteOffset: offset, as: T.self)
    }

    func store<T: BitwiseCopyable>(_ value: T, at offset: Int) {
      unsafe memory.storeBytes(of: value, toByteOffset: offset, as: T.self)
    }

    deinit {
      if unsafe munmap(memory, LaunchTimeline.fileBytes) != 0 {
        LaunchTimeline.log.error("Could not release launch timeline mapping: errno \(errno)")
      }
    }
  }
}
