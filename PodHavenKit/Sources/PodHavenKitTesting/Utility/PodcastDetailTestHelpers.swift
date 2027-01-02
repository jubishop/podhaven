// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
public import PodHavenData
public import Tagged
import Testing

public enum PodcastDetailTestHelpers {
  private static var feedSession: FakeDataFetchable {
    Container.shared.fakePodcastFeedSession()
  }
  private static var observatory: any Observing { Container.shared.observatory() }
  private static var repo: any Databasing { Container.shared.repo() }

  // Drives appear() and waits on the view-facing episode list: every caller
  // seeds at least one episode, and `performAppear` is the only path that
  // hydrates `episodeList`, so a non-empty list is the observable proof the
  // pass ran. The screen disappears when the test ends.
  @MainActor
  public static func appear(_ viewModel: PodcastDetailViewModel) async throws {
    viewModel.appear()
    TestContainerTrait.atEnd { viewModel.disappear() }
    try await Wait.until(
      { @MainActor in
        !viewModel.episodeList.allEntries.isEmpty
      },
      { @MainActor in
        """
        Expected appear to hydrate the episode list.
        entries: \(viewModel.episodeList.allEntries.count)
        podcast: \(viewModel.podcast.toString)
        """
      }
    )
  }

  public static func insertSeriesFromFeed(assetName: String, feedURL: FeedURL) async throws
    -> PodcastSeries
  {
    let data = TestBundle.loadAsset(named: assetName, in: .feedRSS)
    await feedSession.respond(to: feedURL.rawValue, data: data)
    let podcastFeed = try await PodcastFeed.parse(data, from: feedURL)
    return try await repo.insertSeries(podcastFeed.toUnsavedSeries())
  }

  public static func fetchListablePodcast(_ podcastID: Podcast.ID) async throws -> ListablePodcast {
    let results: [PodcastWithEpisodeMetadata<ListablePodcast>] =
      try await observatory.listablePodcastsWithEpisodeMetadata(
        { $0.filter(Podcast.Columns.id == podcastID) },
        limit: 1
      )
      .get()

    return try #require(results.first?.podcast)
  }

  public static func searchResultFeedURL() throws -> FeedURL {
    FeedURL(try #require(URL(string: "https://example.com/search-result.rss")))
  }

  @MainActor
  public static func select(_ viewModel: PodcastDetailViewModel, episodeIDs: [Episode.ID]) throws {
    for episodeID in episodeIDs {
      let entry = try #require(viewModel.episodeList.allEntries.first { $0.episodeID == episodeID })
      viewModel.episodeList.isSelected[entry.id] = true
    }
  }
}
