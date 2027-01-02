// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import IdentifiedCollections
import PodHavenData
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

@Suite("of SearchViewModel selection tests", .container)
@MainActor final class SearchViewModelSelectionTests {
  @DynamicInjected(\.repo) private var repo

  private var feedSession: FakeDataFetchable {
    Container.shared.fakePodcastFeedSession()
  }

  @Test(
    "subscribeSelectedPodcasts saves unsaved results and subscribes them with one count line",
    .timeLimit(.minutes(5))
  )
  func subscribeSelectedSavesAndLogsSummary() async throws {
    let podcastCount = 5
    await SyntheticFeed.respond(feedSession, episodes: 1)

    let viewModel = try await makeViewModel(podcastCount: podcastCount)
    viewModel.podcastList.selectAllEntries()

    let summarized = AsyncLatch<Void>()
    let onCapture: @Sendable (LogCapture.Captured) -> Void = { entry in
      if entry.message.contains("subscribed \(podcastCount) of \(podcastCount)") {
        summarized.open()
      }
    }
    let captured = try await LogCapture.withSink(onCapture: onCapture) { sink in
      viewModel.subscribeSelectedPodcasts()
      try await summarized.wait()
      return sink.captured()
    }

    let podcasts = try await repo.allPodcasts(AppDB.noOp)
    #expect(podcasts.count == podcastCount)
    #expect(podcasts.allSatisfy { $0.subscribed })
    let perPodcastLines = captured.filter { $0.message.contains("to: subscribed") }
    #expect(perPodcastLines.isEmpty, "\(perPodcastLines.map(\.message))")
  }

  @Test(
    "subscribeSelectedPodcasts alerts when a result fails to save and subscribes the rest",
    .timeLimit(.minutes(5))
  )
  func subscribeSelectedAlertsOnSaveFailure() async throws {
    let podcastCount = 3
    let failingIndex = 1
    await SyntheticFeed.respond(feedSession, episodes: 1)
    await feedSession.respond(
      to: SyntheticFeed.url(failingIndex),
      error: URLError(.badServerResponse)
    )

    let viewModel = try await makeViewModel(podcastCount: podcastCount)
    viewModel.podcastList.selectAllEntries()

    let summarized = AsyncLatch<Void>()
    let onCapture: @Sendable (LogCapture.Captured) -> Void = { entry in
      if entry.message.contains("subscribed \(podcastCount - 1) of \(podcastCount)") {
        summarized.open()
      }
    }
    try await LogCapture.withSink(onCapture: onCapture) { _ in
      viewModel.subscribeSelectedPodcasts()
      try await summarized.wait()
    }

    #expect(Container.shared.alert().config?.title == "Error")
    let podcasts = try await repo.allPodcasts(AppDB.noOp)
    #expect(podcasts.count == podcastCount - 1)
    #expect(podcasts.allSatisfy { $0.subscribed })
  }

  // MARK: - Helpers

  private func makeViewModel(podcastCount: Int) async throws -> SearchViewModel {
    let viewModel = SearchViewModel()
    viewModel.podcastList.allEntries = IdentifiedArray(
      uniqueElements: try (0..<podcastCount)
        .map { index in
          PodcastWithEpisodeMetadata(
            podcast: ListedPodcast(
              unsavedSearchResult: try Create.unsavedPodcast(
                feedURL: FeedURL(SyntheticFeed.url(index)),
                title: SyntheticFeed.title(index)
              )
            ),
            episodeCount: 1,
            mostRecentEpisodeDate: nil
          )
        }
    )
    try await Wait.until(
      { @MainActor in viewModel.podcastList.filteredEntries.count == podcastCount },
      { @MainActor in
        "filteredEntries didn't populate; got \(viewModel.podcastList.filteredEntries.count)"
      }
    )
    return viewModel
  }
}
