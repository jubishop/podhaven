// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

@Suite("of listed and displayed models becoming saved ones", .container)
struct GetOrCreateTests {
  @DynamicInjected(\.observatory) private var observatory
  @DynamicInjected(\.repo) private var repo

  private func makeSearchResult(
    resultFeedURL: FeedURL,
    originalPodcast: UnsavedPodcast,
    savedPodcast: ListablePodcast,
    originalEpisodeCount: Int = 3,
    originalMostRecentEpisodeDate: Date? = Date(timeIntervalSince1970: 123)
  ) -> SavedSearchResultPodcast {
    SavedSearchResultPodcast(
      resultFeedURL: resultFeedURL,
      originalPodcast: originalPodcast,
      originalEpisodeCount: originalEpisodeCount,
      originalMostRecentEpisodeDate: originalMostRecentEpisodeDate,
      savedPodcast: savedPodcast
    )
  }

  private func fetchSavedPodcast(_ podcastID: Podcast.ID) async throws -> ListablePodcast {
    let results: [PodcastWithEpisodeMetadata<ListablePodcast>] =
      try await observatory.listablePodcastsWithEpisodeMetadata(
        { $0.filter(Podcast.Columns.id == podcastID) },
        limit: 1
      )
      .get()

    return try #require(results.first?.podcast)
  }

  private func fetchListablePodcastEpisode(
    _ episodeID: Episode.ID
  ) async throws -> ListablePodcastEpisode {
    let listables =
      try await observatory.listablePodcastEpisodes(
        filter: Episode.Columns.id == episodeID
      )
      .get()
    return try #require(listables.first)
  }

  // MARK: - Podcasts

  @Test("a displayed saved podcast returns itself")
  func displayedSavedPodcast() async throws {
    let podcast = try await Create.podcast(title: "Displayed GetOrCreate Saved")
    let displayed = DisplayedPodcast(podcast)

    let resolved = try await displayed.getOrCreatePodcast()

    #expect(resolved.id == podcast.id)
    #expect(resolved.feedURL == podcast.feedURL)
  }

  @Test("a displayed unsaved podcast returns the one already saved")
  func displayedUnsavedPodcast() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/displayed-get-or-create.rss"))
    let podcast = try await Create.podcast(
      feedURL: feedURL,
      title: "Displayed GetOrCreate Unsaved"
    )
    let unsavedPodcast = try Create.unsavedPodcast(
      feedURL: feedURL,
      title: "Stale Unsaved Copy"
    )
    let displayed = DisplayedPodcast(unsavedPodcast)

    let resolved = try await displayed.getOrCreatePodcast()

    #expect(resolved.id == podcast.id)
    #expect(resolved.feedURL == podcast.feedURL)
  }

  @Test("a saved search result returns its podcast")
  func savedSearchResult() async throws {
    let unsavedPodcast = try Create.unsavedPodcast(title: "Search Helper")
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(unsavedPodcast: unsavedPodcast)
    )
    let savedPodcast = try await fetchSavedPodcast(series.podcast.id)

    let searchResult = makeSearchResult(
      resultFeedURL: FeedURL(URL.valid("https://example.com/search-helper.rss")),
      originalPodcast: try Create.unsavedPodcast(
        feedURL: FeedURL(URL.valid("https://example.com/search-helper.rss"))
      ),
      savedPodcast: savedPodcast
    )

    let resolved = try await searchResult.getPodcast()
    #expect(resolved.id == series.podcast.id)
    #expect(resolved.feedURL == series.podcast.feedURL)
  }

  @Test("a listed saved search result returns its podcast")
  func listedSavedSearchResult() async throws {
    let canonicalURL = FeedURL(URL.valid("https://example.com/canonical.rss"))
    let unsavedPodcast = try Create.unsavedPodcast(
      feedURL: canonicalURL,
      title: "Real Podcast"
    )
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(unsavedPodcast: unsavedPodcast)
    )
    let savedPodcast = try await fetchSavedPodcast(series.podcast.id)

    let searchResult = makeSearchResult(
      resultFeedURL: FeedURL(URL.valid("https://example.com/search.rss")),
      originalPodcast: try Create.unsavedPodcast(
        feedURL: FeedURL(URL.valid("https://example.com/search.rss"))
      ),
      savedPodcast: savedPodcast
    )
    let listed = ListedPodcast(savedSearchResult: searchResult)

    let resolved = try await listed.getOrCreatePodcast()
    #expect(resolved.id == series.podcast.id)
    #expect(resolved.feedURL == canonicalURL)
  }

  @Test("a listable podcast returns its full one")
  func listablePodcast() async throws {
    let unsavedPodcast = try Create.unsavedPodcast(title: "Listable Helper")
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(unsavedPodcast: unsavedPodcast)
    )
    let savedPodcast = try await fetchSavedPodcast(series.podcast.id)

    let resolved = try await savedPodcast.getPodcast()
    #expect(resolved.id == series.podcast.id)
    #expect(resolved.feedURL == series.podcast.feedURL)
  }

  // MARK: - Episodes

  @Test("a displayed saved episode returns itself")
  func displayedSavedEpisode() async throws {
    let podcastEpisode = try await Create.podcastEpisode(
      UnsavedPodcastEpisode(
        unsavedPodcast: try Create.unsavedPodcast(title: "Displayed GetOrCreate Saved"),
        unsavedEpisode: try Create.unsavedEpisode(
          guid: "displayed-get-or-create-saved",
          title: "Displayed GetOrCreate Saved Episode"
        )
      )
    )
    let displayed = DisplayedEpisode(podcastEpisode)

    let resolved = try await displayed.getOrCreatePodcastEpisode()

    #expect(resolved.id == podcastEpisode.id)
    #expect(resolved.mediaGUID == podcastEpisode.mediaGUID)
  }

  @Test("a displayed unsaved episode is saved and returned")
  func displayedUnsavedEpisode() async throws {
    let unsavedPodcastEpisode = UnsavedPodcastEpisode(
      unsavedPodcast: try Create.unsavedPodcast(title: "Displayed GetOrCreate Unsaved"),
      unsavedEpisode: try Create.unsavedEpisode(
        guid: "displayed-get-or-create-unsaved",
        title: "Displayed GetOrCreate Unsaved Episode"
      )
    )
    await FeedHelpers.failFetch(of: unsavedPodcastEpisode.unsavedPodcast.feedURL)
    let displayed = DisplayedEpisode(unsavedPodcastEpisode)

    let resolved = try await displayed.getOrCreatePodcastEpisode()

    #expect(resolved.mediaGUID == unsavedPodcastEpisode.mediaGUID)
    #expect(resolved.title == unsavedPodcastEpisode.title)
  }

  @Test("a listed saved episode returns its full one")
  func listedSavedEpisode() async throws {
    let podcastEpisode = try await Create.podcastEpisode(
      UnsavedPodcastEpisode(
        unsavedPodcast: try Create.unsavedPodcast(title: "GetOrCreate Saved"),
        unsavedEpisode: try Create.unsavedEpisode(
          guid: "get-or-create-saved",
          title: "GetOrCreate Saved Episode"
        )
      )
    )
    let listable = try await fetchListablePodcastEpisode(podcastEpisode.id)
    let listed = ListedEpisode(listable)

    let resolved = try await listed.getOrCreatePodcastEpisode()

    #expect(resolved.id == podcastEpisode.id)
    #expect(resolved.mediaGUID == podcastEpisode.mediaGUID)
  }

  @Test("a listed unsaved episode is saved and returned")
  func listedUnsavedEpisode() async throws {
    let unsavedPodcastEpisode = UnsavedPodcastEpisode(
      unsavedPodcast: try Create.unsavedPodcast(title: "GetOrCreate Unsaved Podcast"),
      unsavedEpisode: try Create.unsavedEpisode(
        guid: "get-or-create-unsaved",
        title: "GetOrCreate Unsaved Episode"
      )
    )
    await FeedHelpers.failFetch(of: unsavedPodcastEpisode.unsavedPodcast.feedURL)
    let listed = ListedEpisode(unsavedPodcastEpisode)

    let resolved = try await listed.getOrCreatePodcastEpisode()

    #expect(resolved.mediaGUID == unsavedPodcastEpisode.mediaGUID)
    #expect(resolved.title == unsavedPodcastEpisode.title)
  }
}
