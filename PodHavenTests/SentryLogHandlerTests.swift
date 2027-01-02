// Copyright Justin Bishop, 2026

import FactoryKit
import Logging
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("Sentry structured log transport", .container)
struct SentryLogHandlerTests {
  @Test("Sentry takes only warnings and above, so routine diagnostics stay on the device")
  func takesWarningsAndAbove() {
    #expect(SentryLogHandler(label: "Play/SilenceDiagnostics").logLevel == .warning)
  }

  @Test("An error logged before Sentry starts leaves later warnings reaching Sentry")
  func readsLoggerReplacedAtStart() {
    let sdk = Container.shared.fakeSentrySDK()
    let placeholder = sdk.logger
    let handler = SentryLogHandler(label: "App/LaunchTimeline")
    handler.log(
      event: LogEvent(
        level: .error,
        message: "before start",
        metadata: nil,
        source: "test",
        file: #fileID,
        function: #function,
        line: #line
      )
    )
    sdk.start()
    handler.log(
      event: LogEvent(
        level: .warning,
        message: "after start",
        metadata: nil,
        source: "test",
        file: #fileID,
        function: #function,
        line: #line
      )
    )
    #expect(placeholder.records.map(\.body) == ["before start"])
    #expect(sdk.logger.records.map(\.body) == ["after start"])
  }

  @Test("MetricKit exit summaries forward only public aggregate fields")
  func forwardsOnlyPublicExitSummaryFields() throws {
    let logger = try #require(Container.shared.sentryLogger() as? FakeSentryLogger)
    let handler = SentryLogHandler(label: "App/MetricKit")
    handler.log(
      event: LogEvent(
        level: .critical,
        message: "MetricKit foreground-exit metrics — abnormal: appWatchdog",
        metadata: [
          "metricKit.kind": "aggregate_exits", "metricKit.scope": "foreground",
          "metricKit.periodStart": "2026-09-19T12:00:00Z",
          "metricKit.periodEnd": "2026-09-20T12:00:00Z",
          "metricKit.latestVersion": "1.2.1", "metricKit.payloadBuild": "573",
          "metricKit.multipleVersions": "true", "metricKit.attribution": "reporting_period",
          "appWatchdog": "2", "memoryResourceLimit": "1",
          "metricKitDiagnostic": "private diagnostic", "url": "private media URL",
        ],
        source: "test",
        file: #fileID,
        function: #function,
        line: #line
      )
    )
    let record = try #require(logger.records.first)
    #expect(record.severity == "fatal")
    #expect(record.attributes["metricKit.kind"] as? String == "aggregate_exits")
    #expect(record.attributes["metricKit.scope"] as? String == "foreground")
    #expect(record.attributes["metricKit.periodStart"] as? String == "2026-09-19T12:00:00Z")
    #expect(record.attributes["metricKit.periodEnd"] as? String == "2026-09-20T12:00:00Z")
    #expect(record.attributes["metricKit.latestVersion"] as? String == "1.2.1")
    #expect(record.attributes["metricKit.payloadBuild"] as? String == "573")
    #expect(record.attributes["metricKit.multipleVersions"] as? String == "true")
    #expect(record.attributes["metricKit.attribution"] as? String == "reporting_period")
    #expect(record.attributes["metricKit.appWatchdog"] as? String == "2")
    #expect(record.attributes["metricKit.memoryResourceLimit"] as? String == "1")
    #expect(record.attributes["metricKitDiagnostic"] == nil)
    #expect(record.attributes["url"] == nil)
    #expect(record.attributes["buildNumber"] as? String == AppInfo.buildNumber)
  }

  @Test("Exit summary fields forward only from the MetricKit logger")
  func ignoresExitSummaryFieldsFromOtherSubsystems() throws {
    let logger = try #require(Container.shared.sentryLogger() as? FakeSentryLogger)
    SentryLogHandler(label: "Feed/MetricKit")
      .log(
        event: LogEvent(
          level: .warning,
          message: "same category, other subsystem",
          metadata: ["metricKit.kind": "aggregate_exits", "appWatchdog": "2"],
          source: "test",
          file: #fileID,
          function: #function,
          line: #line
        )
      )
    let record = try #require(logger.records.first)
    #expect(record.attributes["metricKit.kind"] == nil)
    #expect(record.attributes["metricKit.appWatchdog"] == nil)
  }

  @Test("Layout-loop records forward their fields, bounded")
  func forwardsLayoutLoopFields() throws {
    let logger = try #require(Container.shared.sentryLogger() as? FakeSentryLogger)
    let handler = SentryLogHandler(label: "App/Navigation")
    let geometries = [
      "1366.5x1024 safe(24,0,20,0)", "1366.5x974 safe(74,0,20,0)",
      "1366.5x1024 safe(24.5,0,20.5,0)", "1366.5x974 safe(74.5,0,20.5,0)",
    ]
    .joined(separator: " | ")
    let oversized = Array(repeating: geometries, count: 10).joined(separator: " | ")
    for value in [geometries, oversized] {
      handler.log(
        event: LogEvent(
          level: .error,
          message: "Layout feedback loop detected",
          metadata: [
            "layoutLoop.role": "root", "layoutLoop.tab": "settings",
            "layoutLoop.stackDepth": "2", "layoutLoop.changes": "20",
            "layoutLoop.elapsedMs": "3", "layoutLoop.geometries": .string(value),
            "url": "private media URL",
          ],
          source: "test",
          file: #fileID,
          function: #function,
          line: #line
        )
      )
    }
    #expect(logger.records.count == 2)
    let record = try #require(logger.records.first)
    #expect(record.severity == "error")
    #expect(record.attributes["layoutLoop.role"] as? String == "root")
    #expect(record.attributes["layoutLoop.tab"] as? String == "settings")
    #expect(record.attributes["layoutLoop.stackDepth"] as? String == "2")
    #expect(record.attributes["layoutLoop.changes"] as? String == "20")
    #expect(record.attributes["layoutLoop.elapsedMs"] as? String == "3")
    #expect(record.attributes["layoutLoop.geometries"] as? String == geometries)
    #expect(record.attributes["url"] == nil)
    let bounded = try #require(logger.records.last?.attributes["layoutLoop.geometries"] as? String)
    #expect(bounded.count < oversized.count)
    #expect(oversized.hasPrefix(bounded))
  }
}
