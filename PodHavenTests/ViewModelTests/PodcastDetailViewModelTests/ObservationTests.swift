// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import PodHavenData
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

@Suite("of PodcastDetailViewModel observation tests", .container)
@MainActor final class ObservationTests {
  @DynamicInjected(\.alert) private var alert
  @DynamicInjected(\.appDB) private var appDB
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.fakePodcastFeedSession) private var feedSession

  @Test("deleting an observed saved series reparses the feed into unsaved detail")
  func observedDeletionReparsesFeed() async throws {
    let feedURL = FeedURL(URL.valid("https://feeds.simplecast.com/l2i9YnTd"))
    let savedSeries = try await PodcastDetailTestHelpers.insertSeriesFromFeed(
      assetName: "hardfork_short",
      feedURL: feedURL
    )
    let viewModel = PodcastDetailViewModel(
      podcast: DisplayedPodcast(savedSeries.podcast)
    )

    try await PodcastDetailTestHelpers.appear(viewModel)
    await feedSession.respond(
      to: feedURL.rawValue,
      data: TestBundle.loadAsset(named: "hardfork_short", in: .feedRSS)
    )

    try await Container.shared.podcastDeleter().delete(savedSeries.id)

    try await Wait.until(
      { @MainActor in
        viewModel.saved == false
          && viewModel.podcast.loaded != nil
          && viewModel.episodeList.allEntries.isEmpty == false
      },
      { @MainActor in
        """
        Expected deleted saved podcast to reparse back into unsaved detail.
        saved: \(viewModel.saved)
        podcast: \(viewModel.podcast.toString)
        episode count: \(viewModel.episodeList.allEntries.count)
        """
      }
    )
  }

  @Test("deleting an observed saved series alerts when feed recovery fails")
  func observedDeletionFailureAlerts() async throws {
    let savedSeries = try await PodcastDetailTestHelpers.insertSeriesFromFeed(
      assetName: "hardfork_short",
      feedURL: FeedURL(try #require(URL(string: "https://example.com/deleted-podcast.rss")))
    )
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))

    try await PodcastDetailTestHelpers.appear(viewModel)

    // hardfork_short names a new feed URL, which the saved podcast keeps and the re-parse fetches.
    await feedSession.respond(
      to: savedSeries.podcast.feedURL.rawValue,
      error: URLError(.cannotLoadFromNetwork)
    )
    try await Container.shared.podcastDeleter().delete(savedSeries.id)

    try await Wait.until(
      { @MainActor [self] in alert.config != nil },
      { @MainActor [self] in
        """
        Expected failed feed recovery after deletion to alert.
        alert presented: \(alert.config != nil)
        """
      }
    )
  }

  @Test("podcastSeries observation prunes episodes that have been removed from the DB")
  func podcastSeriesObservationPrunesRemovedEpisodes() async throws {
    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(title: "Prune Test"),
        unsavedEpisodes: [
          try Create.unsavedEpisode(guid: "keep-1"),
          try Create.unsavedEpisode(guid: "remove-me"),
          try Create.unsavedEpisode(guid: "keep-2"),
        ]
      )
    )
    let removedID = savedSeries.episodes[1].id

    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))
    try await PodcastDetailTestHelpers.appear(viewModel)
    try await Wait.until(
      { @MainActor in viewModel.episodeList.allEntries.count == 3 },
      { @MainActor in
        "Expected 3 entries after initial observation; got \(viewModel.episodeList.allEntries.count)"
      }
    )

    _ = try await appDB.unsafeTestDB.write { db in
      try Episode.deleteOne(db, key: removedID)
    }

    try await Wait.until(
      { @MainActor in
        viewModel.episodeList.allEntries.count == 2
          && viewModel.episodeList.allEntries.allSatisfy { $0.episodeID != removedID }
      },
      { @MainActor in
        """
        Expected the removed episode to be pruned from allEntries.
        count: \(viewModel.episodeList.allEntries.count)
        episodeIDs: \(viewModel.episodeList.allEntries.map(\.episodeID))
        """
      }
    )
  }
}
