// Copyright Justin Bishop, 2025

import FactoryKit
import FactoryTesting
import Foundation
import Testing

@testable import PodHaven

@Suite("of ITunesService tests", .container)
final class ITunesServiceTests {
  @DynamicInjected(\.iTunesServiceSession) private var iTunesServiceSession
  @DynamicInjected(\.iTunesService) private var iTunesService

  private var session: FakeDataFetchable { iTunesServiceSession as! FakeDataFetchable }

  // MARK: - Tests

  @Test("search podcasts returns filtered results")
  func testSearchPodcasts() async throws {
    let term = "technology"
    let data = TestBundle.loadAsset(named: "search_results", in: .iTunesResults)
    let searchURL = try #require(ITunesURL.searchRequest(for: term, limit: 50).url)
    await session.respond(to: searchURL, data: data)

    let results = try await iTunesService.searchedPodcasts(matching: term, limit: 50)
    #expect(results.count == 2)

    let podcasts = Array(results)
    #expect(podcasts.first?.title == "Lenny's Podcast: Product | Growth | Career")
    #expect(
      podcasts.first?.feedURL
        == FeedURL(URL.valid("https://api.substack.com/feed/podcast/10845.rss"))
    )
    #expect(podcasts.last?.title == "The Daily")
  }

  @Test("top podcasts uses lookup to produce ordered results")
  func testTopPodcastsLookup() async throws {
    let feedData = TestBundle.loadAsset(named: "top_feed", in: .iTunesResults)
    let lookupData = TestBundle.loadAsset(named: "top_lookup", in: .iTunesResults)

    let feedURL = try #require(ITunesURL.topPodcastsRequest(limit: 5).url)
    await session.respond(to: feedURL, data: feedData)

    let lookupURL = try #require(
      ITunesURL.lookupRequest(podcastIDs: [
        ITunesPodcastID(1627920305), ITunesPodcastID(1439393088), ITunesPodcastID(1234567890),
      ])
      .url
    )
    await session.respond(to: lookupURL, data: lookupData)

    let results = try await iTunesService.topPodcasts(limit: 5)
    #expect(results.count == 3)

    let podcasts = Array(results)
    #expect(podcasts[0].title == "Lenny's Podcast: Product | Growth | Career")
    #expect(podcasts[1].title == "The Daily")
    #expect(podcasts[2].title == "Science Friday")
  }

  @Test("top podcasts propagates failures")
  func testTopPodcastsFailure() async throws {
    let feedURL = try #require(ITunesURL.topPodcastsRequest(limit: 5).url)
    await session.respond(to: feedURL, error: URLError(.badServerResponse))

    await #expect(throws: (any Error).self) {
      _ = try await self.iTunesService.topPodcasts(limit: 5)
    }
  }

  @Test("search trims whitespace before querying")
  func testSearchTrimming() async throws {
    let term = " growth "
    let data = TestBundle.loadAsset(named: "search_results", in: .iTunesResults)
    let searchURL = try #require(
      ITunesURL.searchRequest(
        for: term.trimmingCharacters(in: .whitespacesAndNewlines),
        limit: 50
      )
      .url
    )
    await session.respond(to: searchURL, data: data)

    let results = try await iTunesService.searchedPodcasts(matching: term, limit: 50)
    #expect(results.count == 2)
    #expect(
      results.map(\.feedURL)
        .contains(FeedURL(URL.valid("https://api.substack.com/feed/podcast/10845.rss")))
    )
  }

  @Test("trackCount and releaseDate are properly decoded")
  func testTrackCountAndReleaseDate() async throws {
    let podcastID = ITunesPodcastID(1)
    let data = TestBundle.loadAsset(named: "lenny", in: .iTunesResults)
    let lookupURL = try #require(ITunesURL.lookupRequest(podcastIDs: [podcastID]).url)
    await session.respond(to: lookupURL, data: data)

    let results = try await iTunesService.lookupPodcasts(podcastIDs: [podcastID])
    #expect(results.count == 1)

    let podcast = try #require(results.first)
    #expect(podcast.episodeCount == 278)

    let expectedDate = try #require(ISO8601DateFormatter().date(from: "2025-07-17T11:02:00Z"))
    #expect(podcast.mostRecentEpisodeDate == expectedDate)
  }
}
