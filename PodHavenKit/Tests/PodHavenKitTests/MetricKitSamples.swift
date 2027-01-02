// Copyright Justin Bishop, 2026

import Foundation
import MetricKit

// MetricKit's reports have no public initializers, so these decode the JSON it encodes them as.
enum MetricKitSamples {
  // The most frames MetricKit nests in one call stack.
  static let deepestCallStack = 131

  static let period = DateInterval(
    start: Date(timeIntervalSince1970: 1_790_000_000),
    end: Date(timeIntervalSince1970: 1_790_003_600)
  )

  struct StackFrame {
    let binary: String
    let uuid: String
    let offset: UInt64
  }

  struct StackThread {
    var attributed = false
    let frames: [StackFrame]
  }

  struct ExceptionReason: Encodable {
    var composedMessage = "A private message"
    var formatString = "%@"
    var arguments = ["A private message"]
    var exceptionType = "NSInternalInconsistencyException"
    var className = "NSException"
    var exceptionName = "NSInternalInconsistencyException"
  }

  // The fields of a crash other than its call stacks.
  struct Crash: Encodable {
    var exceptionType: Int? = 10
    var exceptionCode: UInt64? = 0
    var signal: Int? = 9
    var terminationReason: String? = "Namespace FRONTBOARD, Code 0x8badf00d"
    var terminationCategory: String? = "watchdog"
    var exceptionReason: ExceptionReason?
  }

  enum Exit: String {
    case normal
    case memoryLimit
    case highCPU
    case systemPressure
    case badAccess
    case abnormal
    case illegalInstruction
    case watchdog
    case fileLock
    case taskTimeout
  }

  // MARK: - Reports

  static func crash(
    _ crash: Crash = Crash(),
    threads: [StackThread] = [mainThread, workerThread],
    slide: UInt64 = 0,
    pid: Int32? = 4242,
    period: DateInterval = period
  ) throws -> DiagnosticReport {
    let fields = String(decoding: try JSONEncoder().encode(crash), as: UTF8.self)
    let tree = #"{"callStackTree":\#(tree(threads, slide: slide))"#
    return try diagnostic(
      "crashDiagnostic",
      json: fields == "{}" ? "\(tree)}" : "\(tree),\(fields.dropFirst())",
      pid: pid,
      period: period
    )
  }

  static func diagnostic(
    _ name: String,
    extraFields: String = "",
    pid: Int32? = 4242,
    period: DateInterval = period
  ) throws -> DiagnosticReport {
    try diagnostic(
      name,
      json: #"{"callStackTree":\#(tree([mainThread, workerThread]))\#(extraFields)}"#,
      pid: pid,
      period: period
    )
  }

  static func metrics(
    foreground: [Exit: Int]? = nil,
    background: [Exit: Int]? = nil,
    version: String = "1.2.1",
    hasEnvironment: Bool = true,
    period: DateInterval = DateInterval(
      start: Date(timeIntervalSince1970: 1_700_000_000),
      duration: 86_400
    )
  ) throws -> MetricReport {
    var values: [String] = []
    if let foreground {
      let exits: [Exit] = [
        .normal, .memoryLimit, .badAccess, .abnormal, .illegalInstruction, .watchdog,
      ]
      values.append(#"{"foregroundTerminationMetric":\#(counts(foreground, of: exits))}"#)
    }
    if let background {
      let exits: [Exit] = [
        .normal, .memoryLimit, .highCPU, .systemPressure, .badAccess, .abnormal,
        .illegalInstruction, .watchdog, .fileLock, .taskTimeout,
      ]
      values.append(#"{"backgroundTerminationMetric":\#(counts(background, of: exits))}"#)
    }
    let environment = """
      "environment":{\(deviceFields),"latestApplicationVersion":"\(version)",\
      "applicationBuildVersion":"573","includesMultipleApplicationVersions":true,\
      "hasExceededStateLimit":false},
      """
    return try decode(
      """
      {"version":"2.0.0",\(timeRange(period)),\(hasEnvironment ? environment : "")\
      "stateEntries":[],"intervalEntries":[{"states":[],"duration":{"unit":"s","value":86400},\
      "values":[\(values.joined(separator: ","))]}]}
      """
    )
  }

  static func metricsWithoutIntervals() throws -> MetricReport {
    try decode(#"{\#(timeRange(period)),"stateEntries":[],"intervalEntries":[]}"#)
  }

  // MARK: - Call Stacks

  static let start = StackFrame(
    binary: "dyld",
    uuid: "3A1E7F20-4B6C-3D5E-8F90-A1B2C3D4E5F6",
    offset: 0x5f0c
  )
  static let appMain = StackFrame(
    binary: "PodHaven",
    uuid: "9C2D4E6F-1A3B-3C5D-9E7F-0A1B2C3D4E5F",
    offset: 0x1a2b0
  )
  static let applicationMain = StackFrame(
    binary: "UIKitCore",
    uuid: "5B7C9D1E-2F3A-3B4C-8D5E-6F7A8B9C0D1E",
    offset: 0x30c4c8
  )
  static let appWork = StackFrame(
    binary: "PodHaven",
    uuid: "9C2D4E6F-1A3B-3C5D-9E7F-0A1B2C3D4E5F",
    offset: 0x8f4c0
  )
  static let trap = StackFrame(
    binary: "libsystem_kernel.dylib",
    uuid: "7D8E9F0A-1B2C-3D4E-8F5A-6B7C8D9E0F1A",
    offset: 0x1234
  )

  static let mainThread = StackThread(
    attributed: true,
    frames: [start, appMain, applicationMain, appWork, trap]
  )
  static let workerThread = StackThread(frames: [appWork, trap])

  static func base(_ binary: String, slide: UInt64 = 0) -> UInt64 {
    let base: UInt64 =
      switch binary {
      case "PodHaven": 0x1_0000_0000
      case "dyld": 0x1_8000_0000
      case "UIKitCore": 0x1_9000_0000
      default: 0x1_a000_0000
      }
    return base + slide
  }

  // MARK: - JSON

  private static let deviceFields = """
    "regionFormat":"US","deviceType":"iPhone17,1","platformArchitecture":"arm64e",\
    "osVersion":{"platform":"iPhone OS","number":"26.1","buildNumber":"23B85"},\
    "bundleIdentifier":"com.artisanalsoftware.PodHaven","lowPowerModeEnabled":false,\
    "isTestFlightApp":true
    """

  private static func diagnostic(
    _ name: String,
    json: String,
    pid: Int32?,
    period: DateInterval
  ) throws -> DiagnosticReport {
    var process = ""
    if let pid { process = #""pid":\#(pid),"# }
    return try decode(
      """
      {"version":"2.0.0",\(timeRange(period)),"environment":{\(deviceFields),\(process)\
      "applicationVersion":"1.4","applicationBuildVersion":"612","signpostData":[],"states":[]},\
      "\(name)":\(json)}
      """
    )
  }

  // Like MetricKit, roots each stack at the crashing frame and nests callers in subFrames.
  private static func tree(_ threads: [StackThread], slide: UInt64 = 0) -> String {
    var names: [String: String] = [:]
    let stacks = threads.map { thread in
      var json = ""
      for frame in thread.frames {
        names[frame.uuid] = frame.binary
        json = """
          {"binaryUUID":"\(frame.uuid)","offsetIntoBinaryTextSegment":\(frame.offset),\
          "address":\(base(frame.binary, slide: slide) + frame.offset),"sampleCount":1,\
          "subFrames":[\(json)]}
          """
      }
      return #"{"threadAttributed":\#(thread.attributed),"rootFrames":[\#(json)]}"#
    }
    let binaries = names.map { uuid, name in #"{"uuid":"\#(uuid)","name":"\#(name)"}"# }
    return """
      {"callStackPerThread":true,"binaryInfo":[\(binaries.joined(separator: ","))],\
      "callStackThreads":[\(stacks.joined(separator: ","))]}
      """
  }

  private static func counts(_ counts: [Exit: Int], of exits: [Exit]) -> String {
    let fields = exits.map { #""\#($0.rawValue)TerminationCount":\#(counts[$0] ?? 0)"# }
    return "{\(fields.joined(separator: ","))}"
  }

  private static func timeRange(_ period: DateInterval) -> String {
    """
    "timeRange":{"begin":\(period.start.timeIntervalSinceReferenceDate),\
    "end":\(period.end.timeIntervalSinceReferenceDate)}
    """
  }

  private static func decode<Report: Decodable>(_ json: String) throws -> Report {
    try JSONDecoder().decode(Report.self, from: Data(json.utf8))
  }
}
