// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import IdentifiedCollections
import PodHavenData
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

@Suite("of podcast delete confirmation tests", .container)
@MainActor final class PodcastDeleteConfirmationTests {
  @DynamicInjected(\.observatory) private var observatory
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.fakePodcastFeedSession) private var feedSession

  @Test("deleting one podcast from a list asks first, keeps it on Cancel, and deletes on Delete")
  func listSingleDeleteConfirms() async throws {
    let kept = try await insertPodcast(titled: "Kept Podcast")
    let deleted = try await insertPodcast(titled: "Deleted Podcast")
    let entries = try await observatory.listablePodcastsWithEpisodeMetadata().get()
    let viewModel = PodcastsListViewModel(title: "Test")

    viewModel.deletePodcast(try #require(entries.first { $0.id == kept }).podcast)
    let cancelled = try await answerAlert("Cancel")

    #expect(cancelled.title == "Delete Podcast?")
    #expect(cancelled.message == "Are you sure you want to delete \"Kept Podcast\"?")
    #expect(try await repo.podcast(kept) != nil)

    viewModel.deletePodcast(try #require(entries.first { $0.id == deleted }).podcast)
    let confirmed = try await answerAlert("Delete")

    #expect(confirmed.message == "Are you sure you want to delete \"Deleted Podcast\"?")
    try await waitUntilDeleted([deleted])
    #expect(try await repo.podcast(kept) != nil)
  }

  @Test("deleting selected podcasts asks first, keeps them on Cancel, and deletes on Delete")
  func listBulkDeleteConfirms() async throws {
    let first = try await insertPodcast(titled: "First")
    let second = try await insertPodcast(titled: "Second")
    let unselected = try await insertPodcast(titled: "Unselected")
    let viewModel = PodcastsListViewModel(title: "Test")
    try await loadAllPodcasts(into: viewModel)
    viewModel.podcastList.isSelected[first] = true
    viewModel.podcastList.isSelected[second] = true

    viewModel.deleteSelectedPodcasts()
    let cancelled = try await answerAlert("Cancel")

    #expect(cancelled.title == "Delete Podcasts?")
    #expect(cancelled.message == "Are you sure you want to delete 2 podcasts?")
    for podcastID in [first, second, unselected] {
      #expect(try await repo.podcast(podcastID) != nil)
    }

    viewModel.deleteSelectedPodcasts()
    try await answerAlert("Delete")

    try await waitUntilDeleted([first, second])
    #expect(try await repo.podcast(unselected) != nil)
  }

  @Test("deleting from podcast detail asks first, keeps it on Cancel, and deletes on Delete")
  func detailDeleteConfirms() async throws {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(title: "Detail Podcast"),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )
    // An on-screen delete re-parses the feed; a failed parse would raise a second alert.
    await feedSession.respond(
      to: series.podcast.feedURL.rawValue,
      data: TestBundle.loadAsset(named: "hardfork_short", in: .feedRSS)
    )
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(series.podcast))
    try await PodcastDetailTestHelpers.appear(viewModel)

    viewModel.delete()
    let cancelled = try await answerAlert("Cancel")

    #expect(cancelled.title == "Delete Podcast?")
    #expect(cancelled.message == "Are you sure you want to delete \"Detail Podcast\"?")
    #expect(try await repo.podcast(series.id) != nil)

    viewModel.delete()
    try await answerAlert("Delete")

    try await waitUntilDeleted([series.id])
  }

  @Test("delete after disappear removes the podcast from the repo")
  func deleteAfterDisappearRemovesPodcast() async throws {
    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(title: "Delete Offscreen"),
        unsavedEpisodes: [try Create.unsavedEpisode(title: "Episode 1")]
      )
    )
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))
    try await PodcastDetailTestHelpers.appear(viewModel)

    viewModel.disappear()
    viewModel.delete()
    try await answerAlert("Delete")

    try await Wait.until(
      { @MainActor in
        let series = try await self.repo.storedSeries(savedSeries.id)
        return series == nil
      },
      { @MainActor in "Expected off-screen delete to remove the podcast." }
    )
  }

  @Test("deleteSelectedPodcasts alerts when the confirmed delete fails")
  func deleteSelectedAlertsOnFailure() async throws {
    let podcastIDs = [
      try await insertPodcast(titled: "First"), try await insertPodcast(titled: "Second"),
    ]
    let viewModel = PodcastsListViewModel(title: "Test")
    try await loadAllPodcasts(into: viewModel)
    viewModel.podcastList.selectAllEntries()
    let fakeRepo = try #require(repo as? FakeRepo)
    // Holds the failure until the confirmation closes, so its alert can't race the dismissal.
    let confirmationClosed = AsyncLatch<Void>()
    await fakeRepo.beforeNextBulkPodcastDelete {
      try await confirmationClosed.wait()
      throw TestError.simulatedFailure
    }

    viewModel.deleteSelectedPodcasts()
    try await answerAlert("Delete")
    confirmationClosed.open(())

    let alert = Container.shared.alert()
    try await Wait.until(
      { @MainActor in alert.config?.title == "Error" },
      { "deleteSelectedPodcasts never alerted on the failed delete" }
    )
    for podcastID in podcastIDs {
      #expect(try await repo.podcast(podcastID) != nil)
    }
  }

  // MARK: - Helpers

  private func loadAllPodcasts(into viewModel: PodcastsListViewModel) async throws {
    let entries = try await observatory.listablePodcastsWithEpisodeMetadata().get()
    viewModel.podcastList.allEntries = IdentifiedArray(uniqueElements: entries)
    try await Wait.until(
      { @MainActor in viewModel.podcastList.filteredEntries.count == entries.count },
      { @MainActor in
        "Expected \(entries.count) entries; got \(viewModel.podcastList.filteredEntries.count)"
      }
    )
  }

  private func insertPodcast(titled title: String) async throws -> Podcast.ID {
    try await repo.insertSeries(
      UnsavedPodcastSeries(unsavedPodcast: try Create.unsavedPodcast(title: title))
    )
    .id
  }

  private func waitUntilDeleted(_ podcastIDs: [Podcast.ID]) async throws {
    try await Wait.until(
      { @MainActor in
        for podcastID in podcastIDs where try await self.repo.podcast(podcastID) != nil {
          return false
        }
        return true
      },
      { @MainActor in "Expected podcasts \(podcastIDs) to be deleted" }
    )
  }
}
