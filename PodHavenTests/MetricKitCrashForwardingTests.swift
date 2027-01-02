// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Logging
import MetricKit
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Sentry
import Testing

@testable import PodHaven

@Suite("of MetricKit crash forwarding tests", .container)
struct MetricKitCrashForwardingTests {
  private typealias Samples = MetricKitSamples

  private struct Capture: Sendable {
    let event: Data
    let attachmentName: String?
    let attachmentType: String?
    let attachment: Data?
  }

  private struct Values<Value: Decodable>: Decodable {
    let values: [Value]
  }

  private struct WireFrame: Decodable, Equatable {
    let package: String?
    let instructionAddr: String?
    let imageAddr: String?
    let inApp: Bool?
  }

  private struct WireStacktrace: Decodable {
    let frames: [WireFrame]
  }

  private struct WireThread: Decodable {
    let id: Int
    let crashed: Bool?
    let stacktrace: WireStacktrace
  }

  private struct WireSignal: Decodable {
    let number: Int
    let name: String?
  }

  private struct WireMeta: Decodable {
    let signal: WireSignal?
  }

  private struct WireMechanism: Decodable {
    let type: String
    let handled: Bool?
    let synthetic: Bool?
    let meta: WireMeta?
  }

  private struct WireException: Decodable {
    let type: String?
    let value: String?
    let mechanism: WireMechanism?
    let threadId: Int?
    let stacktrace: WireStacktrace?
  }

  private struct WireImage: Decodable {
    let type: String?
    let debugId: String?
    let imageAddr: String?
    let codeFile: String?
  }

  private struct WireDebugMeta: Decodable {
    let images: [WireImage]
  }

  private struct WireAppContext: Decodable {
    let appVersion: String?
    let appBuild: String?
  }

  private struct WireObjectiveCException: Decodable {
    let name: String
    let className: String
    let type: String
  }

  private struct WireCrashContext: Decodable {
    let termination: String
    let attribution: String
    let observation: String
    let deliverySessionID: String
    let appVersion: String
    let appBuild: String
    let osVersion: String
    let platformArchitecture: String
    let deviceType: String
    let bundleIdentifier: String
    let pid: Int32?
    let periodStart: String
    let periodEnd: String
    let exceptionType: Int?
    let exceptionCode: Int?
    let signal: Int?
    let terminationReason: String?
    let terminationCategory: String?
    let objectiveCException: WireObjectiveCException?
    let threads: Int
    let omittedThreads: Int
    let frames: Int
    let truncatedThreads: Int
    let rawPayloadBytes: Int
    let rawPayloadAttachment: String
  }

  private struct WireLaunchTimeline: Decodable {
    let attribution: String
    let pid: Int32?
    let prewarmed: Bool?
    let sessionID: String?
    let lastMilestone: String?
    let millisecondsAfterOrigin: [String: Int]?
  }

  private struct WireContexts: Decodable {
    let app: WireAppContext?
    let metrickitCrash: WireCrashContext
    let launchTimeline: WireLaunchTimeline?
  }

  private struct WireEvent: Decodable {
    let level: String
    let release: String?
    let dist: String?
    let fingerprint: [String]?
    let tags: [String: String]?
    let timestamp: Double?
    let exception: Values<WireException>
    let threads: Values<WireThread>
    let debugMeta: WireDebugMeta
    let contexts: WireContexts
  }

  private static func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }

  private static func wireFrames(_ frames: [Samples.StackFrame]) -> [WireFrame] {
    frames.map { frame in
      WireFrame(
        package: frame.binary,
        instructionAddr: hex(Samples.base(frame.binary) + frame.offset),
        imageAddr: hex(Samples.base(frame.binary)),
        inApp: frame.binary == "PodHaven"
      )
    }
  }

  private func captures(_ reports: [DiagnosticReport]) -> [Capture] {
    let captured = ThreadSafe<[Capture]>([])
    Container.shared.metricKitCrashCapture.context(.test) {
      { event, attachments in
        #expect(attachments.count <= 1)
        let attachment = attachments.first
        let json: Data
        do {
          json = try JSONSerialization.data(withJSONObject: event.serialize())
        } catch {
          Issue.record(error)
          return
        }
        let capture = Capture(
          event: json,
          attachmentName: attachment?.filename,
          attachmentType: attachment?.contentType,
          attachment: attachment?.data
        )
        captured { $0.append(capture) }
      }
    }
    let monitor = Container.shared.metricKitMonitor()
    for report in reports {
      monitor.receive(report)
    }
    return captured()
  }

  private func decode(_ capture: Capture) throws -> WireEvent {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(WireEvent.self, from: capture.event)
  }

  // Early MetricKit 27 lacks the reports' own ==, and it lists binaries in no fixed order.
  private func json(_ data: Data) throws -> NSDictionary {
    let object = try JSONSerialization.jsonObject(with: data, options: .mutableContainers)
    let report = try #require(object as? NSMutableDictionary)
    for case let diagnostic as NSDictionary in report.allValues {
      guard let tree = diagnostic["callStackTree"] as? NSMutableDictionary else { continue }
      tree["binaryInfo"] = NSSet(array: try #require(tree["binaryInfo"] as? [Any]))
    }
    return report
  }

  // MARK: - Capture

  @Test(
    "a crash or memory exception from a period when reports were off is neither logged nor sent"
  )
  @MainActor func diagnosticsFromBeforeReportsAreSkipped() throws {
    let samples = [
      try Samples.crash(), try Samples.diagnostic("memoryExceptionDiagnostic"),
    ]
    let reports = Container.shared.problemReports()
    try reports.turn(on: false)
    Container.shared.fakeDate().freeze(at: Samples.period.start.addingTimeInterval(1))
    try reports.turn(on: true)

    let (captured, logs) = LogCapture.withSink { sink in
      (captures(samples), sink.captured().filter { $0.label == "App/MetricKit" })
    }

    #expect(captured.isEmpty)
    #expect(logs.map(\.level) == [.debug, .debug])
  }

  @Test("a watchdog crash diagnostic produces one Sentry capture attributed to its own build")
  func watchdogCrashIsCaptured() throws {
    let report = try Samples.crash()
    let (captured, logs) = LogCapture.withSink { sink in
      (captures([report]), sink.captured().filter { $0.label == "App/MetricKit" })
    }

    #expect(captured.count == 1)
    let capture = try #require(captured.first)
    let event = try decode(capture)

    #expect(event.level == "fatal")
    #expect(event.release == "com.artisanalsoftware.PodHaven@1.4+612")
    #expect(event.dist == "612")
    #expect(
      event.release != "\(AppInfo.bundleIdentifier)@\(AppInfo.version)+\(AppInfo.buildNumber)"
    )
    #expect(event.timestamp == Samples.period.start.timeIntervalSince1970)
    #expect(event.tags?["metrickit-crash"] == "watchdog")
    #expect(event.contexts.app?.appVersion == "1.4")
    #expect(event.contexts.app?.appBuild == "612")

    let exception = try #require(event.exception.values.first)
    #expect(event.exception.values.count == 1)
    #expect(exception.type == "MXCrashDiagnostic")
    #expect(exception.value == "Watchdog termination (EXC_CRASH, SIGKILL)")
    #expect(exception.mechanism?.type == "MXCrashDiagnostic")
    #expect(exception.mechanism?.handled == false)
    #expect(exception.mechanism?.synthetic == true)
    #expect(exception.mechanism?.meta?.signal?.number == 9)
    #expect(exception.mechanism?.meta?.signal?.name == "SIGKILL")

    #expect(event.threads.values.map(\.id) == [0, 1])
    #expect(event.threads.values.map(\.crashed) == [true, false])
    #expect(exception.threadId == 0)
    let expectedFrames = Self.wireFrames(Samples.mainThread.frames)
    #expect(exception.stacktrace?.frames == expectedFrames)
    #expect(event.threads.values.first?.stacktrace.frames == expectedFrames)

    let images = event.debugMeta.images
    #expect(images.count == 4)
    #expect(Set(images.compactMap(\.debugId)) == Set(Samples.mainThread.frames.map(\.uuid)))
    #expect(images.allSatisfy { $0.type == "macho" })
    let app = try #require(images.first { $0.codeFile == "PodHaven" })
    #expect(app.debugId == Samples.appMain.uuid)
    #expect(app.imageAddr == Self.hex(Samples.base("PodHaven")))

    let context = event.contexts.metrickitCrash
    #expect(context.termination == "watchdog")
    #expect(context.attribution == "diagnostic_metadata")
    #expect(context.observation == "delivery_launch")
    #expect(context.deliverySessionID == FileLogHandler.sessionID)
    #expect(context.appVersion == "1.4")
    #expect(context.appBuild == "612")
    #expect(context.osVersion == "iPhone OS 26.1 (23B85)")
    #expect(context.platformArchitecture == "arm64e")
    #expect(context.deviceType == "iPhone17,1")
    #expect(context.bundleIdentifier == "com.artisanalsoftware.PodHaven")
    #expect(context.pid == 4242)
    #expect(context.periodStart == Samples.period.start.ISO8601Format())
    #expect(context.periodEnd == Samples.period.end.ISO8601Format())
    #expect(context.exceptionType == 10)
    #expect(context.exceptionCode == 0)
    #expect(context.signal == 9)
    #expect(context.terminationReason == "Namespace FRONTBOARD, Code 0x8badf00d")
    #expect(context.terminationCategory == "watchdog")
    #expect(context.objectiveCException == nil)
    #expect(context.threads == 2)
    #expect(context.omittedThreads == 0)
    #expect(context.frames == 7)
    #expect(context.truncatedThreads == 0)

    let raw = try #require(capture.attachment)
    #expect(try json(raw) == json(JSONEncoder().encode(report)))
    #expect(capture.attachmentName == "metrickit-crash-diagnostic.json")
    #expect(capture.attachmentType == "application/json")
    #expect(context.rawPayloadBytes == raw.count)
    #expect(context.rawPayloadAttachment == "included")
    #expect(event.contexts.launchTimeline?.attribution == "not_retained")
    #expect(event.contexts.launchTimeline?.pid == 4242)

    let local = logs.filter { $0.message == "MetricKit crash diagnostic received" }
    #expect(local.count == 1)
    #expect(local.first?.level == .notice)
    #expect(local.first?.metadata["metricKitDiagnostic"] == String(decoding: raw, as: UTF8.self))
  }

  @Test("a memory exception produces one Sentry capture with its call stack and build")
  func memoryExceptionIsCaptured() throws {
    let report = try Samples.diagnostic("memoryExceptionDiagnostic")
    let (captured, logs) = LogCapture.withSink { sink in
      (captures([report]), sink.captured().filter { $0.label == "App/MetricKit" })
    }

    #expect(captured.count == 1)
    let capture = try #require(captured.first)
    let event = try decode(capture)
    #expect(event.level == "fatal")
    #expect(event.release == "com.artisanalsoftware.PodHaven@1.4+612")
    #expect(event.fingerprint == ["{{ default }}", "metrickit-crash", "memory_limit"])
    #expect(event.tags?["metrickit-crash"] == "memory_limit")

    let exception = try #require(event.exception.values.first)
    #expect(exception.type == "MXCrashDiagnostic")
    #expect(exception.value == "Memory-limit termination")
    #expect(exception.mechanism?.handled == false)
    #expect(exception.mechanism?.meta?.signal == nil)
    #expect(exception.stacktrace?.frames == Self.wireFrames(Samples.mainThread.frames))
    #expect(event.debugMeta.images.count == 4)

    let context = event.contexts.metrickitCrash
    #expect(context.termination == "memory_limit")
    #expect(context.appBuild == "612")
    #expect(context.pid == 4242)
    #expect(context.exceptionType == nil)
    #expect(context.signal == nil)
    #expect(event.contexts.launchTimeline?.pid == 4242)
    let raw = try #require(capture.attachment)
    #expect(try json(raw) == json(JSONEncoder().encode(report)))

    let local = logs.filter { $0.message == "MetricKit memoryException diagnostic received" }
    #expect(local.map(\.level) == [.notice])
    #expect(local.first?.metadata["metricKitDiagnostic"] == String(decoding: raw, as: UTF8.self))
  }

  // Leaves this process a later launch than one with the pid of the sample crash.
  private func retainKilledLaunch() {
    let start = Date(timeIntervalSince1970: 1_789_999_000)
    Container.shared.launchProcess.register {
      LaunchProcess(pid: 4242, start: start, prewarmed: false)
    }
    Container.shared.fakeDate().freeze(at: start.addingTimeInterval(8.5))
    Container.shared.launchTimeline().record(.sentryStarted)
    Container.shared.launchProcess.register {
      LaunchProcess(pid: 5353, start: start.addingTimeInterval(7_200), prewarmed: false)
    }
    Container.shared.launchTimeline.reset(.scope)
  }

  @Test("a forwarded crash carries the retained timeline of the launch it killed")
  func crashCarriesKilledLaunchTimeline() throws {
    retainKilledLaunch()

    let captured = captures([try Samples.crash()])

    let event = try decode(try #require(captured.first))
    let timeline = try #require(event.contexts.launchTimeline)
    #expect(timeline.attribution == "pid_match")
    #expect(timeline.pid == 4242)
    #expect(timeline.prewarmed == false)
    #expect(timeline.sessionID == FileLogHandler.sessionID)
    #expect(timeline.lastMilestone == "sentryStarted")
    #expect(timeline.millisecondsAfterOrigin == ["sentryStarted": 8_500])
  }

  // MetricKit leaves the process ID out or gives zero when it has none.
  @Test(
    "a crash without a process ID is reported but not matched to a launch",
    arguments: [nil, 0] as [Int32?]
  )
  func crashWithoutPIDIsUnmatched(pid: Int32?) throws {
    retainKilledLaunch()

    let captured = captures([try Samples.crash(pid: pid)])

    #expect(captured.count == 1)
    let event = try decode(try #require(captured.first))
    #expect(event.fingerprint == ["{{ default }}", "metrickit-crash", "watchdog"])
    #expect(
      event.exception.values.first?.stacktrace?.frames
        == Self.wireFrames(Samples.mainThread.frames)
    )
    #expect(event.contexts.metrickitCrash.appBuild == "612")
    #expect(event.contexts.metrickitCrash.pid == nil)
    #expect(event.contexts.launchTimeline?.attribution == "missing_pid")
    #expect(event.contexts.launchTimeline?.pid == nil)
    #expect(event.contexts.launchTimeline?.sessionID == nil)
  }

  @Test("the grouping key ignores per-occurrence values and separates termination categories")
  func groupingKeyIsStable() throws {
    let first = Samples.Crash(
      terminationReason:
        "Namespace FRONTBOARD, Code 0x8badf00d, application<com.artisanalsoftware.PodHaven>:101"
    )
    let second = Samples.Crash(
      exceptionCode: 7,
      terminationReason:
        "Namespace FRONTBOARD, Code 0x8badf00d, application<com.artisanalsoftware.PodHaven>:202"
    )
    let killed = Samples.Crash(terminationReason: nil, terminationCategory: nil)
    let later = DateInterval(
      start: Date(timeIntervalSince1970: 1_791_000_000),
      duration: 86_400
    )
    let captured = captures([
      try Samples.crash(first),
      try Samples.crash(second, slide: 0x4c_0000, period: later),
      try Samples.crash(killed, period: later),
    ])

    let events = try captured.map(decode)
    #expect(events.count == 3)
    #expect(events[0].fingerprint == ["{{ default }}", "metrickit-crash", "watchdog"])
    #expect(events[1].fingerprint == events[0].fingerprint)
    #expect(events[2].fingerprint == ["{{ default }}", "metrickit-crash", "sigkill"])
    #expect(events[0].exception.values.first?.type == events[1].exception.values.first?.type)
    #expect(events[0].exception.values.first?.value == events[1].exception.values.first?.value)
    let firstFrames = try #require(events[0].exception.values.first?.stacktrace?.frames)
    let secondFrames = try #require(events[1].exception.values.first?.stacktrace?.frames)
    #expect(firstFrames.map(\.package) == secondFrames.map(\.package))
    #expect(firstFrames.map(\.inApp) == secondFrames.map(\.inApp))
    #expect(firstFrames.map(\.instructionAddr) != secondFrames.map(\.instructionAddr))
  }

  // MARK: - Eligibility

  @Test(
    "kills the in-process reporter cannot observe are forwarded with their termination category",
    arguments: [
      (9, 10, nil, "sigkill"),
      (nil, nil, "watchdog", "watchdog"),
      (9, 10, "watchdog", "watchdog"),
      (9, 10, "fileLock", "sigkill"),
      (9, 10, "taskTimeout", "sigkill"),
      (9, 11, nil, "resource_limit"),
      (nil, 12, nil, "guard"),
    ] as [(Int?, Int?, String?, String)]
  )
  func eligibleTerminations(
    signal: Int?,
    exceptionType: Int?,
    terminationCategory: String?,
    expected: String
  ) throws {
    let crash = Samples.Crash(
      exceptionType: exceptionType,
      signal: signal,
      terminationReason: nil,
      terminationCategory: terminationCategory
    )
    let captured = captures([try Samples.crash(crash)])

    #expect(captured.count == 1)
    let event = try decode(try #require(captured.first))
    #expect(event.contexts.metrickitCrash.termination == expected)
    #expect(event.contexts.metrickitCrash.terminationCategory == terminationCategory)
    #expect(event.contexts.metrickitCrash.signal == signal)
    #expect(event.contexts.metrickitCrash.exceptionType == exceptionType)
  }

  @Test(
    "crashes the in-process reporter captures stay local",
    arguments: [
      (11, 1, "badAccess"),
      (6, 10, "abnormal"),
      (5, 6, nil),
      (4, 2, "illegalInstruction"),
      (15, nil, nil),
      (nil, nil, nil),
    ] as [(Int?, Int?, String?)]
  )
  func ineligibleCrashesStayLocal(
    signal: Int?,
    exceptionType: Int?,
    terminationCategory: String?
  ) throws {
    let crash = Samples.Crash(
      exceptionType: exceptionType,
      signal: signal,
      terminationReason: nil,
      terminationCategory: terminationCategory
    )
    let report = try Samples.crash(crash)
    let (captured, logs) = LogCapture.withSink { sink in
      (captures([report]), sink.captured())
    }

    #expect(captured.isEmpty)
    #expect(
      logs.filter { $0.message == "MetricKit crash diagnostic received" && $0.level == .notice }
        .count == 1
    )
  }

  @Test(
    "hang, CPU, disk-write, and launch diagnostics stay with the native integration",
    arguments: [
      ("hang", #","hangDuration":{"unit":"s","value":2}"#),
      (
        "cpuException",
        #","totalCPUTime":{"unit":"s","value":9},"totalSampledTime":{"unit":"s","value":9}"#
      ),
      ("diskWriteException", #","totalBytesWritten":{"unit":"B","value":1024}"#),
      ("appLaunch", #","launchDuration":{"unit":"s","value":4}"#),
    ]
  )
  func otherDiagnosticsAreNotCaptured(category: String, extraFields: String) throws {
    let report = try Samples.diagnostic("\(category)Diagnostic", extraFields: extraFields)
    let (captured, logs) = LogCapture.withSink { sink in
      (captures([report]), sink.captured().filter { $0.label == "App/MetricKit" })
    }

    #expect(captured.isEmpty)
    #expect(logs.map(\.message) == ["MetricKit \(category) diagnostic received"])
    #expect(logs.map(\.level) == [.notice])
    let raw = try #require(logs.first?.metadata["metricKitDiagnostic"])
    #expect(try json(Data(raw.utf8)) == json(JSONEncoder().encode(report)))
  }

  // MARK: - Bounds

  @Test("an oversized raw payload is reported without its attachment")
  func oversizedPayloadOmitsAttachment() throws {
    let crash = Samples.Crash(
      terminationReason: String(repeating: "x", count: MetricKitCrashReport.maximumAttachmentBytes)
    )
    let captured = captures([try Samples.crash(crash)])

    let capture = try #require(captured.first)
    #expect(captured.count == 1)
    #expect(capture.attachment == nil)
    let context = try decode(capture).contexts.metrickitCrash
    #expect(context.rawPayloadAttachment == "omitted_over_limit")
    #expect(context.rawPayloadBytes > MetricKitCrashReport.maximumAttachmentBytes)
    #expect(context.terminationReason?.count == MetricKitCrashReport.maximumReasonLength)
  }

  @Test("an Objective-C exception message never leaves the device")
  func objectiveCExceptionOmitsAttachment() throws {
    let reason = Samples.ExceptionReason()
    let captured = captures([try Samples.crash(Samples.Crash(exceptionReason: reason))])

    let capture = try #require(captured.first)
    #expect(capture.attachment == nil)
    #expect(!String(decoding: capture.event, as: UTF8.self).contains(reason.composedMessage))
    let context = try decode(capture).contexts.metrickitCrash
    #expect(context.rawPayloadAttachment == "omitted_exception_message")
    #expect(context.objectiveCException?.name == "NSInternalInconsistencyException")
    #expect(context.objectiveCException?.className == "NSException")
  }

  // Encoding a report recurses once per nested frame on the caller's stack, so this also shows that
  // the deepest one MetricKit makes fits a cooperative thread.
  @Test("threads and frames stay bounded at MetricKit's deepest call stack")
  func eventSizeIsBounded() throws {
    let deep = Samples.StackThread(
      attributed: true,
      frames: [Samples.start]
        + (0..<(Samples.deepestCallStack - 2))
        .map {
          Samples.StackFrame(
            binary: "PodHaven",
            uuid: Samples.appMain.uuid,
            offset: UInt64(0x1000 + $0)
          )
        }
        + [Samples.trap]
    )
    let threads =
      Array(repeating: Samples.workerThread, count: MetricKitCrashReport.maximumThreads + 3)
      + [deep]
    let captured = captures([try Samples.crash(threads: threads)])

    let event = try decode(try #require(captured.first))
    let context = event.contexts.metrickitCrash
    #expect(event.threads.values.count == MetricKitCrashReport.maximumThreads + 1)
    #expect(context.threads == MetricKitCrashReport.maximumThreads + 1)
    #expect(context.omittedThreads == 3)
    #expect(context.truncatedThreads == 1)
    let crashed = try #require(event.threads.values.first { $0.crashed == true })
    #expect(crashed.id == threads.count - 1)
    #expect(event.exception.values.first?.threadId == crashed.id)
    #expect(
      crashed.stacktrace.frames
        == Self.wireFrames(Array(deep.frames.suffix(MetricKitCrashReport.maximumFramesPerThread)))
    )
    #expect(
      context.frames
        == MetricKitCrashReport.maximumThreads * Samples.workerThread.frames.count
        + MetricKitCrashReport.maximumFramesPerThread
    )
  }

  @Test("captures per reporting period are capped and the overflow is logged")
  func capturesPerPeriodAreCapped() throws {
    let report = try Samples.crash()
    let later = try Samples.crash(
      period: DateInterval(start: Samples.period.end, duration: 3_600)
    )
    let count = MetricKitCrashReport.maximumCapturesPerPeriod + 2
    let (captured, logs) = LogCapture.withSink { sink in
      (
        captures(Array(repeating: report, count: count) + [later]),
        sink.captured().filter { $0.label == "App/MetricKit" }
      )
    }

    #expect(captured.count == MetricKitCrashReport.maximumCapturesPerPeriod + 1)
    #expect(
      logs.filter { $0.message == "MetricKit crash diagnostic received" }.count == count + 1
    )
    #expect(logs.filter { $0.level == .warning }.count == 2)
  }

  @Test("a crash without a call stack is logged and not reported")
  func missingCallStackIsNotCaptured() throws {
    let report = try Samples.crash(threads: [])
    let (captured, logs) = LogCapture.withSink { sink in
      (captures([report]), sink.captured())
    }

    #expect(captured.isEmpty)
    #expect(logs.contains { $0.level == .error && $0.message.contains("watchdog") })
  }
}
