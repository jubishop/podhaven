// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Sentry
import Testing
import UIKit

@testable import PodHaven

@Suite("Sentry event processor", .container)
struct SentryEventProcessorTests {
  @Test("events describe attachment file availability without including paths or contents")
  func attachmentAvailabilityIsIncluded() throws {
    let fileManager = Container.shared.fileManager()
    try fileManager.writeDataSynchronously(
      Data("private log contents".utf8),
      to: AppInfo.recentLogFileURL
    )
    let processed = try #require(
      Container.shared.sentryEventProcessor().process(Sentry.Event(level: .error))
    )
    let context = try #require(processed.context?["recent_log_files"] as? [String: Any])
    let app = try #require(context["app"] as? [String: Any])
    let widget = try #require(context["widget"] as? [String: Any])
    #expect(app["status"] as? String == "present")
    #expect(app["bytes"] as? Int64 == 20)
    #expect(app["limitBytes"] as? Int == AppInfo.recentLogMaxFileSizeBytes)
    #expect(widget["status"] as? String == "missing")
    #expect(context["observation"] as? String == "capture_time")
    #expect(context["observationSessionID"] as? String == FileLogHandler.sessionID)
    // Someone who never turned reports off gets the files whole.
    #expect(context["attachedSince"] == nil)
    let json = String(decoding: try JSONSerialization.data(withJSONObject: context), as: UTF8.self)
    #expect(!json.contains("private log contents"))
    #expect(!json.contains(AppInfo.recentLogFileURL.path))
    #expect(!json.contains(WidgetInfo.recentLogFileURL.path))
  }

  @Test("an unavailable tail reports its state without dropping the event")
  func unavailableTailDoesNotDropEvent() throws {
    let fileManager = try #require(Container.shared.fileManager() as? FakeFileManager)
    try fileManager.writeDataSynchronously(Data("log".utf8), to: AppInfo.recentLogFileURL)
    fileManager.setFileSizeError(CocoaError(.fileReadNoPermission), for: AppInfo.recentLogFileURL)
    let processed = try #require(
      Container.shared.sentryEventProcessor().process(Sentry.Event(level: .fatal))
    )
    let context = try #require(processed.context?["recent_log_files"] as? [String: Any])
    let app = try #require(context["app"] as? [String: Any])
    #expect(app["status"] as? String == "unavailable")
    #expect(app["bytes"] == nil)
  }

  @Test("only recovered same-process App Hangs receive performance context")
  func onlyRecoveredAppHangsReceivePerformanceContext() throws {
    Container.shared.podcastDetailPerformanceDiagnostics()
      .measure(
        .episodeProjection,
        episodeCount: 10
      ) {}
    let processor = Container.shared.sentryEventProcessor()

    let recovered = try #require(
      processor.process(Self.event(type: "App Hang Fully Blocked", mechanism: "AppHang"))
    )
    #expect(recovered.context?["podcast_detail_performance"] != nil)

    let fatal = try #require(
      processor.process(
        Self.event(type: "Fatal App Hang Fully Blocked", mechanism: "AppHang")
      )
    )
    #expect(fatal.context?["podcast_detail_performance"] == nil)

    let metricKit = try #require(
      processor.process(Self.event(type: "MXHangDiagnostic", mechanism: "mx_hang_diagnostic"))
    )
    #expect(metricKit.context?["podcast_detail_performance"] == nil)
  }

  @Test("a hang's context leaves out what came before someone turned reports on again")
  @MainActor func hangContextStartsWithReports() throws {
    let performance = Container.shared.podcastDetailPerformanceDiagnostics()
    let activation = Container.shared.processActivationDiagnostics()
    let reports = Container.shared.problemReports()
    let turnedOn = Date(timeIntervalSince1970: 1_798_000_000)
    Container.shared.fakeDate().freeze(at: turnedOn.addingTimeInterval(-1))
    try reports.turn(on: false)
    performance.measure(.episodeProjection, episodeCount: 10) {}
    activation.record(.activated)
    Container.shared.fakeDate().freeze(at: turnedOn)
    try reports.turn(on: true)
    performance.measure(.episodeProjection, episodeCount: 20) {}
    activation.record(.contentInserted)

    let hang = try #require(
      Container.shared.sentryEventProcessor()
        .process(Self.event(type: "App Hang Fully Blocked", mechanism: "AppHang"))
    )

    let samples = hang.context?["podcast_detail_performance"]?["samples"] as? [[String: Any]]
    #expect(samples?.map { $0["episodeCount"] as? Int } == [20])
    let milestones = hang.context?["process_activation"]?["milestones"] as? [[String: Any]]
    #expect(milestones?.map { $0["milestone"] as? String } == ["contentInserted"])
  }

  @Test("only recovered same-process App Hangs receive the process activation timeline")
  func onlyRecoveredAppHangsReceiveActivationContext() throws {
    let diagnostics = Container.shared.processActivationDiagnostics()
    diagnostics.recordLaunch(applicationState: .background, prewarmed: false)
    diagnostics.record(.activated)
    diagnostics.record(.contentInserted)
    let processor = Container.shared.sentryEventProcessor()

    let recovered = try #require(
      processor.process(Self.event(type: "App Hang Non Fully Blocked", mechanism: "AppHang"))
    )
    let context = try #require(recovered.context?["process_activation"] as? [String: Any])
    #expect(context["launchApplicationState"] as? String == "background")
    #expect(context["prewarmed"] as? Bool == false)
    let milestones = try #require(context["milestones"] as? [[String: Any]])
    #expect(
      milestones.map { $0["milestone"] as? String } == ["launched", "activated", "contentInserted"]
    )

    let fatal = try #require(
      processor.process(
        Self.event(type: "Fatal App Hang Fully Blocked", mechanism: "AppHang")
      )
    )
    #expect(fatal.context?["process_activation"] == nil)

    let metricKit = try #require(
      processor.process(Self.event(type: "MXHangDiagnostic", mechanism: "mx_hang_diagnostic"))
    )
    #expect(metricKit.context?["process_activation"] == nil)

    let error = try #require(processor.process(Sentry.Event(level: .error)))
    #expect(error.context?["process_activation"] == nil)
  }

  @Test("MetricKit disk-write diagnostics remain filtered")
  func diskWriteDiagnosticsRemainFiltered() {
    let event = Self.event(
      type: "MXDiskWriteException",
      mechanism: "mx_disk_write_exception"
    )
    #expect(Container.shared.sentryEventProcessor().process(event) == nil)
  }

  private static func event(type: String, mechanism: String) -> Sentry.Event {
    let event = Sentry.Event(level: .error)
    let exception = Exception(value: type, type: type)
    exception.mechanism = Mechanism(type: mechanism)
    event.exceptions = [exception]
    return event
  }
}
