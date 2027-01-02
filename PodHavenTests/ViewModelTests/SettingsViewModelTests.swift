// Copyright Justin Bishop, 2026

import AppTelemetry
import FactoryKit
import Foundation
import GRDB
import Logging
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of SettingsViewModel tests", .container)
@MainActor final class SettingsViewModelTests {
  @DynamicInjected(\.alert) private var alert
  @DynamicInjected(\.problemReports) private var problemReports
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.userSettings) private var userSettings

  @Test("the problem reports switch starts on and turns reports off and on")
  func problemReportsSwitch() {
    let viewModel = SettingsViewModel()
    #expect(viewModel.sendsProblemReports)

    viewModel.sendsProblemReports = false
    #expect(!viewModel.sendsProblemReports)
    #expect(problemReports.choice == .off)

    viewModel.sendsProblemReports = true
    #expect(viewModel.sendsProblemReports)
    #expect(problemReports.isOn)
    #expect(alert.config == nil)
  }

  @Test("a problem reports choice that can't be saved alerts and still takes effect")
  func unsavedProblemReportsChoiceAlerts() throws {
    let fileManager = try #require(Container.shared.fileManager() as? FakeFileManager)
    fileManager.setWriteError(
      CocoaError(.fileWriteOutOfSpace),
      for: ProblemReports.choiceFileURL
    )
    let viewModel = SettingsViewModel()

    viewModel.sendsProblemReports = false

    #expect(!viewModel.sendsProblemReports)
    #expect(alert.config != nil)
  }

  @Test("committing a max queue length saves it and trims the queue to it")
  func commitMaxQueueLengthTrimsQueue() async throws {
    _ = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: try (0..<5)
          .map { order in
            try Create.unsavedEpisode(queueOrder: order, queueDate: Date())
          }
      )
    )
    let viewModel = SettingsViewModel()

    viewModel.commitMaxQueueLength(3)

    #expect(userSettings.maxQueueLength == 3)
    let repo = repo
    try await Wait.until(
      { try await repo.db.read { db in try Episode.all().queued().fetchCount(db) } == 3 },
      { "The queue should be trimmed to the committed length" }
    )
    #expect(alert.config == nil)
  }

  @Test("a failed queue trim after committing a max queue length alerts")
  func commitMaxQueueLengthFailureAlerts() async throws {
    let fakeQueue = try #require(queue as? FakeQueue)
    fakeQueue.beforeNextEnforceMaxQueueLength { throw TestError.simulatedFailure }
    let viewModel = SettingsViewModel()

    try await LogCapture.withSink { sink in
      viewModel.commitMaxQueueLength(30)

      let alert = alert
      try await Wait.until(
        { @MainActor in alert.config != nil },
        { "A failed queue trim should alert" }
      )
      #expect(alert.config?.title == "Error")
      #expect(userSettings.maxQueueLength == 30)
      #expect(
        sink.captured()
          .contains {
            $0.level == .error && $0.message.contains("maxQueueLength: enforce failed 30")
          }
      )
    }
  }

  @Test(
    "a cancelled queue trim after committing a max queue length logs without alerting",
    .timeLimit(.minutes(5))
  )
  func commitMaxQueueLengthCancellationDoesNotAlert() async throws {
    let fakeQueue = try #require(queue as? FakeQueue)
    fakeQueue.beforeNextEnforceMaxQueueLength { throw CancellationError() }
    let viewModel = SettingsViewModel()
    let logged = AsyncLatch<Void>()

    let onCapture: @Sendable (LogCapture.Captured) -> Void = { entry in
      if entry.message.contains("maxQueueLength: enforce failed 30") { logged.open() }
    }
    try await LogCapture.withSink(onCapture: onCapture) { _ in
      viewModel.commitMaxQueueLength(30)

      try await logged.wait()
      #expect(alert.config == nil)
    }
  }
}
