// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Logging
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of what Sentry gets under the problem reports choice", .container, .timeLimit(.minutes(5)))
@MainActor struct ProblemReportsTests {
  private var reports: ProblemReports { Container.shared.problemReports() }

  // One test, since the SDK it starts is global to the process. Sentry uploads in order, so a report
  // that shouldn't go would come before the feedback sent after it.
  @Test("only feedback goes while reports are off, and nothing from then goes once they are on")
  func sentryGetsWhatTheChoiceAllows() async throws {
    let settings = SettingsViewModel()
    let tracking = Container.shared.fakeAppHangTracking()
    SentryHelpers.useSDK()
    let capture = SentrySDKCapture()
    defer { capture.close() }

    // A report waits for a connection, which is back as soon as turning reports off ends uploads. Sentry
    // tries again at times of its own, so one such try always comes before that.
    capture.start(reports)
    try recordActivity("before")
    SentryHelpers.failOPMLImport()
    await capture.expectFailedRequest()
    await capture.retry()
    tracking.resume()
    settings.sendsProblemReports = false
    #expect(tracking.state == .paused)

    try recordActivity("while off")
    SentryHelpers.failOPMLImport()
    try sendFeedback()
    let feedback = try await capture.nextItems()
    #expect(feedback.first?.type == "feedback")
    #expect(
      feedback.dropFirst().compactMap(\.filename).sorted() == [
        "log.ndjson", "recent-log.ndjson", "recent-widget-log.ndjson", "widget-log.ndjson",
      ]
    )

    await capture.quit()
    // A launch reads the saved choice again.
    Container.shared.problemReports.reset(.scope)
    capture.start(reports)
    try recordActivity("while off after a relaunch")
    SentryHelpers.failOPMLImport()
    try sendFeedback()
    #expect(try await capture.nextItems().first?.type == "feedback")

    tracking.resume()
    settings.sendsProblemReports = true
    #expect(tracking.state == .paused)
    try recordActivity("after")
    SentryHelpers.failOPMLImport()
    // Feedback goes again when the switch cuts its upload short.
    let event = try await capture.nextItems { $0.first?.type != "feedback" }
    #expect(event.first?.type == "event")
    let logs = Dictionary(
      uniqueKeysWithValues: event.compactMap { item in item.filename.map { ($0, item.data) } }
    )
    for filename in ["recent-log.ndjson", "recent-widget-log.ndjson"] {
      let log = String(decoding: try #require(logs[filename]), as: UTF8.self)
      #expect(log.contains("activity after"))
      #expect(!log.contains("activity before"))
      #expect(!log.contains("activity while off"))
    }
    let siri = try JSONDecoder()
      .decode(
        [SiriResolutionJournal.Record].self,
        from: #require(logs[SiriAppGroupFile.appResolutions.rawValue])
      )
    #expect(siri.map(\.summary.outcome) == ["after"])
  }

  // Adds to every log that events attach.
  private func recordActivity(_ when: String) throws {
    for file in [AppInfo.recentLogFileURL, WidgetInfo.recentLogFileURL] {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      FileLogHandler(
        label: "PodHaven/ProblemReports",
        fileURL: file,
        maxFileSizeBytes: AppInfo.recentLogMaxFileSizeBytes,
        targetFileSizeBytes: AppInfo.recentLogTargetFileSizeBytes,
        writeSynchronously: { _ in true }
      )
      .log(event: FileLogBacklog.event("activity \(when)"))
    }
    let diagnostics = Container.shared.siriResolutionDiagnostics()
    SiriResolutionOperation(
      mode: "resolve",
      intent: SiriTestIntent.named("Private query"),
      report: diagnostics.record
    )
    .finish(outcome: when)
  }

  private func sendFeedback() throws {
    for file in [AppInfo.logFileURL, WidgetInfo.logFileURL] {
      try Data("{\"message\":\"full log\"}\n".utf8).write(to: file)
    }
    let form = FeedbackFormViewModel()
    form.message = "Reports are off, and this still goes."
    #expect(form.sendFeedback() == .queued)
  }
}
