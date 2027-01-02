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

@Suite("of MetricKitMonitor tests", .container, .timeLimit(.minutes(5)))
struct MetricKitMonitorTests {
  private struct ExitEvent {
    let level: SentryLevel
    let message: String?
    let fingerprint: [String]?
    let tags: [String: String]?
    let context: [String: String]?
    let backgroundExecutions: Data?
  }

  private struct BackgroundExecutions: Decodable {
    struct Launch: Decodable {
      let executions: [Execution]
    }

    struct Execution: Decodable {
      let name: String
      let kind: String
      let heldAtExit: Int
    }

    let coverage: String
    let launches: [Launch]
  }

  private func sentryEvents(_ reports: [MetricReport]) -> [ExitEvent] {
    let captured = ThreadSafe<[ExitEvent]>([])
    Container.shared.metricKitExitCapture.context(.test) {
      { event in
        var backgroundExecutions: Data?
        if let context = event.context?["background_executions"] {
          do {
            backgroundExecutions = try JSONSerialization.data(withJSONObject: context)
          } catch {
            Issue.record(error, "background_executions is not JSON")
          }
        }
        let exitEvent = ExitEvent(
          level: event.level,
          message: event.message?.formatted,
          fingerprint: event.fingerprint,
          tags: event.tags,
          context: event.context?["metrickit_exit"] as? [String: String],
          backgroundExecutions: backgroundExecutions
        )
        captured { $0.append(exitEvent) }
      }
    }
    let monitor = Container.shared.metricKitMonitor()
    for report in reports {
      monitor.receive(report)
    }
    return captured()
  }

  // MARK: - Reading

  @Test("the started monitor receives metric and diagnostic reports")
  func startedMonitorReceivesReports() async throws {
    let exitCaptured = AsyncLatch<Void>()
    let crashCaptured = AsyncLatch<Void>()
    Container.shared.metricKitExitCapture.context(.test) { { _ in exitCaptured.open() } }
    Container.shared.metricKitCrashCapture.context(.test) { { _, _ in crashCaptured.open() } }
    let reports = FakeMetricKitReports()
    Container.shared.metricKitReports.context(.test) { reports }

    Container.shared.metricKitMonitor().start()
    reports.deliver(try MetricKitSamples.metrics(background: [.watchdog: 1]))
    reports.deliver(try MetricKitSamples.crash())

    try await exitCaptured.wait()
    try await crashCaptured.wait()
  }

  @Test(
    "releasing the monitor or the long-lived tasks stops reading reports",
    arguments: [true, false]
  )
  func releasingStopsReading(releasesMonitor: Bool) async throws {
    let reports = FakeMetricKitReports()
    Container.shared.metricKitReports.context(.test) { reports }
    Container.shared.metricKitMonitor().start()

    if releasesMonitor {
      Container.shared.metricKitMonitor.reset(.scope)
    } else {
      Container.shared.longLivedTasks.reset(.scope)
    }

    try await reports.waitForReadersToStop()
  }

  // MARK: - Exits

  @Test("exits from a period when reports were off are neither logged nor sent")
  @MainActor func exitsFromBeforeReportsAreSkipped() throws {
    let report = try MetricKitSamples.metrics(background: [.memoryLimit: 1])
    let reports = Container.shared.problemReports()
    try reports.turn(on: false)
    Container.shared.fakeDate().freeze(at: report.timeRange.start.addingTimeInterval(1))
    try reports.turn(on: true)

    try LogCapture.withSink { sink in
      #expect(sentryEvents([report]).isEmpty)
      let logs = sink.captured().filter { $0.label == "App/MetricKit" }
      #expect(logs.map(\.level) == [.debug])

      try reports.turn(on: false)
      Container.shared.fakeDate().freeze(at: report.timeRange.start)
      try reports.turn(on: true)
      #expect(sentryEvents([report]).count == 1)
    }
  }

  @Test("foreground watchdog and memory-limit counts reach the diagnostic logger")
  func foregroundExitsReachDiagnosticLogger() throws {
    let report = try MetricKitSamples.metrics(
      foreground: [.memoryLimit: 2, .watchdog: 1],
      background: [.normal: 4]
    )
    LogCapture.withSink { sink in
      Container.shared.metricKitMonitor().receive(report)
      let captured = sink.captured().filter { $0.label == "App/MetricKit" }
      #expect(captured.count == 2)
      for entry in captured {
        #expect(entry.metadata["metricKit.kind"] == "aggregate_exits")
        #expect(entry.metadata["metricKit.periodStart"] == "2023-11-14T22:13:20Z")
        #expect(entry.metadata["metricKit.periodEnd"] == "2023-11-15T22:13:20Z")
        #expect(entry.metadata["metricKit.latestVersion"] == "1.2.1")
        #expect(entry.metadata["metricKit.payloadBuild"] == "573")
        #expect(entry.metadata["metricKit.multipleVersions"] == "true")
        #expect(entry.metadata["metricKit.attribution"] == "reporting_period")
      }
      let foreground = captured.first { $0.metadata["metricKit.scope"] == "foreground" }
      #expect(foreground?.level == .error)
      #expect(
        foreground?.message
          == "MetricKit foreground-exit metrics — abnormal: memoryResourceLimit, appWatchdog"
      )
      #expect(foreground?.metadata["appWatchdog"] == "1")
      #expect(foreground?.metadata["memoryResourceLimit"] == "2")
      #expect(foreground?.metadata["badAccess"] == "0")
      let background = captured.first { $0.metadata["metricKit.scope"] == "background" }
      #expect(background?.level == .info)
      #expect(background?.message == "MetricKit background-exit metrics — routine")
      #expect(background?.metadata["normalAppExit"] == "4")
    }
  }

  @Test(
    "each abnormal foreground reason sends one event named for it",
    arguments: [
      (.memoryLimit, "memoryResourceLimit"),
      (.badAccess, "badAccess"),
      (.abnormal, "abnormal"),
      (.illegalInstruction, "illegalInstruction"),
      (.watchdog, "appWatchdog"),
    ] as [(MetricKitSamples.Exit, String)]
  )
  func foregroundReasonsAreReported(exit: MetricKitSamples.Exit, reason: String) throws {
    try expectOneEvent(from: MetricKitSamples.metrics(foreground: [exit: 1]), "foreground", reason)
  }

  @Test(
    "each abnormal background reason sends one event named for it",
    arguments: [
      (.memoryLimit, "memoryResourceLimit"),
      (.highCPU, "cpuResourceLimit"),
      (.badAccess, "badAccess"),
      (.abnormal, "abnormal"),
      (.illegalInstruction, "illegalInstruction"),
      (.watchdog, "appWatchdog"),
      (.fileLock, "suspendedWithLockedFile"),
      (.taskTimeout, "backgroundTaskAssertionTimeout"),
    ] as [(MetricKitSamples.Exit, String)]
  )
  func backgroundReasonsAreReported(exit: MetricKitSamples.Exit, reason: String) throws {
    try expectOneEvent(from: MetricKitSamples.metrics(background: [exit: 1]), "background", reason)
  }

  private func expectOneEvent(
    from report: MetricReport,
    _ scope: String,
    _ reason: String
  ) throws {
    let events = sentryEvents([report])
    #expect(events.count == 1)
    let event = try #require(events.first)
    #expect(event.level == .error)
    #expect(event.message == "MetricKit \(scope)-exit metrics — abnormal: \(reason)")
    #expect(event.fingerprint == ["metrickit-exit", scope, reason])
    #expect(event.tags == ["metrickit-exit": scope])
    let counts = try #require(event.context).filter { !$0.key.hasPrefix("metricKit.") }
    #expect(counts.count == (scope == "foreground" ? 6 : 10))
    #expect(counts.filter { $0.value != "0" } == [reason: "1"])
  }

  @Test("routine exits and a report without exits send no event")
  func routineExitsSendNoEvent() throws {
    let events = sentryEvents([
      try MetricKitSamples.metrics(
        foreground: [.normal: 3],
        background: [.normal: 4, .systemPressure: 2]
      ),
      try MetricKitSamples.metrics(),
      try MetricKitSamples.metricsWithoutIntervals(),
    ])
    #expect(events.isEmpty)
  }

  @Test("exit attribution stays bounded and does not invent a missing environment")
  func exitAttributionIsBounded() throws {
    let reports = [
      try MetricKitSamples.metrics(
        background: [.normal: 1],
        version: String(repeating: "v", count: 1_000)
      ),
      try MetricKitSamples.metrics(background: [.normal: 1], hasEnvironment: false),
    ]
    let logs = LogCapture.withSink { sink in
      for report in reports { Container.shared.metricKitMonitor().receive(report) }
      return sink.captured()
    }

    try #require(logs.count == 2)
    #expect(logs[0].metadata["metricKit.latestVersion"]?.count == 64)
    for field in ["latestVersion", "payloadBuild", "multipleVersions"] {
      #expect(logs[1].metadata["metricKit.\(field)"] == "unknown")
    }
    #expect(logs[1].metadata["metricKit.periodStart"] == "2023-11-14T22:13:20Z")
  }

  @Test("abnormal exit summaries reach Sentry grouped by scope and abnormal reasons")
  func abnormalExitSummariesGroupByScopeAndReasons() throws {
    let events = sentryEvents([
      try MetricKitSamples.metrics(background: [.systemPressure: 7, .badAccess: 1]),
      try MetricKitSamples.metrics(background: [.systemPressure: 6, .watchdog: 1]),
      try MetricKitSamples.metrics(background: [.normal: 9, .watchdog: 4]),
      try MetricKitSamples.metrics(foreground: [.watchdog: 1]),
      try MetricKitSamples.metrics(foreground: [.badAccess: 1, .watchdog: 2]),
    ])

    #expect(
      events.map(\.fingerprint) == [
        ["metrickit-exit", "background", "badAccess"],
        ["metrickit-exit", "background", "appWatchdog"],
        ["metrickit-exit", "background", "appWatchdog"],
        ["metrickit-exit", "foreground", "appWatchdog"],
        ["metrickit-exit", "foreground", "badAccess", "appWatchdog"],
      ]
    )
    try #require(events.count == 5)
    #expect(events.allSatisfy { $0.level == .error })
    #expect(events[1].message == events[2].message)

    let badAccess = try #require(events.first)
    #expect(badAccess.message == "MetricKit background-exit metrics — abnormal: badAccess")
    #expect(badAccess.tags == ["metrickit-exit": "background"])
    let context = try #require(badAccess.context)
    #expect(context["badAccess"] == "1")
    #expect(context["memoryPressure"] == "7")
    #expect(context["appWatchdog"] == "0")
    #expect(context["metricKit.scope"] == "background")
    #expect(context["metricKit.kind"] == "aggregate_exits")
    #expect(context["metricKit.periodStart"] == "2023-11-14T22:13:20Z")
    #expect(context["metricKit.periodEnd"] == "2023-11-15T22:13:20Z")
    #expect(context["metricKit.payloadBuild"] == "573")
    #expect(context["metricKit.multipleVersions"] == "true")
    #expect(events[3].tags == ["metrickit-exit": "foreground"])
    #expect(events[3].context?["metricKit.scope"] == "foreground")
  }

  @Test("an assertion-timeout summary names the background task an earlier launch held")
  @MainActor func assertionTimeoutSummaryNamesHeldBackgroundTask() throws {
    let periodStart = Date(timeIntervalSince1970: 1_700_000_000)
    Container.shared.fakeDate().freeze(at: periodStart.addingTimeInterval(100))
    Container.shared.launchProcess.register {
      LaunchProcess(pid: 11, start: periodStart.addingTimeInterval(-60), prewarmed: false)
    }
    let backgroundTask = BackgroundTask.start(withName: "databaseMaintenance")
    defer { backgroundTask.end() }
    Container.shared.launchProcess.register {
      LaunchProcess(pid: 12, start: periodStart.addingTimeInterval(90_000), prewarmed: false)
    }
    Container.shared.launchTimeline.reset(.scope)

    let events = sentryEvents([
      try MetricKitSamples.metrics(background: [.watchdog: 1, .taskTimeout: 1]),
      try MetricKitSamples.metrics(background: [.watchdog: 1]),
    ])

    try #require(events.count == 2)
    let data = try #require(events[0].backgroundExecutions)
    let executions = try JSONDecoder().decode(BackgroundExecutions.self, from: data)
    #expect(executions.coverage == "complete")
    let launch = try #require(executions.launches.first)
    #expect(launch.executions.map(\.name) == ["databaseMaintenance"])
    #expect(launch.executions.first?.kind == "uiApplication")
    #expect(launch.executions.first?.heldAtExit == 1)
    #expect(events[1].backgroundExecutions == nil)
  }
}
