// Copyright Justin Bishop, 2026

import AppTelemetry
import FactoryKit
import Foundation
import Logging
import PodHavenKit
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of ProblemReports tests", .container, .timeLimit(.minutes(5)))
@MainActor struct ProblemReportsTests {
  private var reports: ProblemReports { Container.shared.problemReports() }
  private var fileManager: FakeFileManager {
    Container.shared.fakeFileManager()
  }

  // A launch reads the saved choice again.
  private func relaunch() {
    Container.shared.problemReports.reset(.scope)
  }

  // MARK: - Saved choice

  @Test("reports are on until someone turns them off, and each choice survives a relaunch")
  func choiceSurvivesRelaunch() throws {
    #expect(reports.choice == .on(since: nil))

    try reports.turn(on: false)
    relaunch()
    #expect(reports.choice == .off)

    let turnedOn = Date(timeIntervalSince1970: 1_798_000_000.123)
    Container.shared.fakeDate().freeze(at: turnedOn)
    try reports.turn(on: true)
    relaunch()
    #expect(reports.choice == .on(since: turnedOn))
  }

  @Test("choosing what is already chosen keeps when reports were turned on")
  func repeatedChoiceKeepsItsDate() throws {
    try reports.turn(on: true)
    #expect(reports.choice == .on(since: nil))
  }

  @Test("a choice that can't be read keeps reports off")
  func unreadableChoiceIsOff() throws {
    try fileManager.writeDataSynchronously(Data("{".utf8), to: ProblemReports.choiceFileURL)

    let logs = LogCapture.withSink { sink in
      #expect(reports.choice == .off)
      return sink.captured()
    }

    #expect(logs.contains { $0.label == "App/ProblemReports" && $0.level == .error })
  }

  @Test("a choice that can't be saved still takes effect")
  func unsavedChoiceTakesEffect() throws {
    fileManager.setWriteError(
      CocoaError(.fileWriteOutOfSpace),
      for: ProblemReports.choiceFileURL
    )

    #expect(throws: CocoaError.self) { try reports.turn(on: false) }

    #expect(reports.choice == .off)
  }

  // MARK: - What Sentry gets

  // One test, since the SDK it starts is global to the process. Sentry uploads in order, so a report
  // that shouldn't go would come before the feedback sent after it.
  @Test("only feedback goes while reports are off, and nothing from then goes once they are on")
  func sentryGetsWhatTheChoiceAllows() async throws {
    let tracking = try #require(Container.shared.appHangTracking() as? FakeAppHangTracking)
    // Restores production's, once resolving the tracking above has registered the test's own.
    Container.shared.opmlDiagnosticCapture.reset(.context)
    Container.shared.submitSentryFeedback.reset(.context)
    let capture = SentrySDKCapture()
    defer { capture.close() }

    // A report waits for a connection, which is back as soon as turning reports off ends uploads. Sentry
    // tries again at times of its own, so one such try always comes before that.
    capture.start(reports)
    try recordActivity("before")
    failOPMLImport()
    await capture.expectFailedRequest()
    await capture.retry()
    tracking.resume()
    try reports.turn(on: false)
    #expect(tracking.state == .paused)

    try recordActivity("while off")
    failOPMLImport()
    try sendFeedback()
    let feedback = try await capture.nextItems()
    #expect(feedback.first?.type == "feedback")
    #expect(
      feedback.dropFirst().compactMap(\.filename).sorted() == [
        "log.ndjson", "recent-log.ndjson", "recent-widget-log.ndjson", "widget-log.ndjson",
      ]
    )

    await capture.quit()
    relaunch()
    capture.start(reports)
    try recordActivity("while off after a relaunch")
    failOPMLImport()
    try sendFeedback()
    #expect(try await capture.nextItems().first?.type == "feedback")

    tracking.resume()
    try reports.turn(on: true)
    #expect(tracking.state == .paused)
    try recordActivity("after")
    failOPMLImport()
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

  private func failOPMLImport() {
    Container.shared.opmlImportDiagnostics.reset(.scope)
    Container.shared.opmlImportDiagnostics()
      .parseFailed(TestError.simulatedFailure, data: Data("<opml".utf8), fileName: "broken.opml")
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
