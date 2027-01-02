// Copyright Justin Bishop, 2026

import AppTelemetry
import FactoryKit
import Foundation
import Logging
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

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
}
