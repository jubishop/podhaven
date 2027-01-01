// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKitTesting
import SwiftUI
import Testing

@testable import PodHaven

@Suite("of DebugSectionViewModel tests", .container)
@MainActor final class DebugSectionViewModelTests {
  @DynamicInjected(\.alert) private var alert
  @DynamicInjected(\.bgTaskScheduler) private var bgTaskScheduler
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.userSettings) private var userSettings

  @Test("loadPendingEmbeddings counts the episodes still needing embeddings")
  func loadPendingEmbeddings() async throws {
    _ = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: try (0..<3).map { _ in try Create.unsavedEpisode() }
      )
    )
    let viewModel = DebugSectionViewModel()
    #expect(viewModel.pendingEmbeddings == nil)

    await viewModel.loadPendingEmbeddings()

    #expect(viewModel.pendingEmbeddings == 3)
  }

  @Test("loadDBStats reads the database's file stats")
  func loadDBStats() async throws {
    let viewModel = DebugSectionViewModel()
    #expect(viewModel.dbStats == nil)

    await viewModel.loadDBStats()

    let dbStats = try #require(viewModel.dbStats)
    #expect(dbStats.pageCount > 0)
    #expect(dbStats.pageSize > 0)
    #expect(dbStats.byteCount == dbStats.pageCount * dbStats.pageSize)
  }

  @Test("showPendingBackgroundTasks reads the pending requests and alerts with them")
  func showPendingBackgroundTasks() async throws {
    let scheduler = try #require(bgTaskScheduler as? FakeBGTaskScheduler)
    scheduler.addPendingIdentifier("com.artisanalsoftware.PodHaven.test")
    let viewModel = DebugSectionViewModel()

    viewModel.showPendingBackgroundTasks()

    let alert = alert
    try await Wait.until(
      { @MainActor in alert.config != nil },
      { "Showing pending background tasks should alert" }
    )
    #expect(alert.config?.title == "Pending Tasks")
    #expect(scheduler.pendingTaskRequestsCallCount == 1)
  }

  @Test("enableWriteProbe reads and writes the write probe setting")
  func enableWriteProbe() {
    let viewModel = DebugSectionViewModel()
    #expect(viewModel.enableWriteProbe.wrappedValue == false)

    viewModel.enableWriteProbe.wrappedValue = true

    #expect(userSettings.enableWriteProbe)
    #expect(viewModel.enableWriteProbe.wrappedValue)
  }
}
