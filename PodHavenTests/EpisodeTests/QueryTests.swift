// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import PodHavenData
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

@Suite("of Episode query tests", .container)
class EpisodeQueryTests {
  @DynamicInjected(\.repo) private var repo

  @Test("that latestEpisode returns the most recent episode for a podcast")
  func latestEpisode() async throws {
    let unsavedPodcast = try Create.unsavedPodcast()

    let oldestEpisode = try Create.unsavedEpisode(pubDate: 100.minutesAgo)
    let middleEpisode = try Create.unsavedEpisode(pubDate: 50.minutesAgo)
    let newestEpisode = try Create.unsavedEpisode(pubDate: 10.minutesAgo)

    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [oldestEpisode, newestEpisode, middleEpisode]
      )
    )

    let latestEpisode = try await repo.latestEpisode(for: podcastSeries.podcast.id)

    #expect(latestEpisode != nil)
    #expect(latestEpisode?.guid == newestEpisode.guid)
    #expect(latestEpisode?.pubDate.approximatelyEquals(newestEpisode.pubDate) == true)
  }

  @Test("that latestEpisode returns nil when podcast has no episodes")
  func latestEpisodeNoPodcast() async throws {
    let unsavedPodcast = try Create.unsavedPodcast()
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(unsavedPodcast: unsavedPodcast, unsavedEpisodes: [])
    )
    let latestEpisode = try await repo.latestEpisode(for: podcastSeries.id)

    #expect(latestEpisode == nil)
  }

  @Test("that unfinishedEpisode prefers the given episode only when it is unfinished there")
  func unfinishedEpisodePreference() async throws {
    let tiedDate = 10.minutesAgo
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [
          try Create.unsavedEpisode(pubDate: 100.minutesAgo),
          try Create.unsavedEpisode(pubDate: tiedDate),
          try Create.unsavedEpisode(pubDate: tiedDate),
          try Create.unsavedEpisode(pubDate: 1.minutesAgo, finishDate: Date()),
        ]
      )
    )
    let otherSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )
    let ids = series.episodes.map(\.id)

    func chosen(preferring episodeID: Episode.ID?) async throws -> Episode.ID? {
      try await repo.unfinishedEpisode(for: series.id, preferring: episodeID)?.id
    }
    #expect(try await chosen(preferring: nil) == ids[1])
    #expect(try await chosen(preferring: ids[0]) == ids[0])
    #expect(try await chosen(preferring: ids[3]) == ids[1])
    #expect(try await chosen(preferring: otherSeries.episodes[0].id) == ids[1])
  }

  @Test("that unfinishedEpisode returns nil when every episode is finished")
  func unfinishedEpisodeExhausted() async throws {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode(finishDate: Date())]
      )
    )

    #expect(
      try await repo.unfinishedEpisode(for: series.id, preferring: series.episodes[0].id) == nil
    )
  }

  @Test("podcastEpisodes(_:) returns rows in input order")
  func podcastEpisodesPreservesInputOrder() async throws {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [
          try Create.unsavedEpisode(guid: "ep-a"),
          try Create.unsavedEpisode(guid: "ep-b"),
          try Create.unsavedEpisode(guid: "ep-c"),
          try Create.unsavedEpisode(guid: "ep-d"),
        ]
      )
    )
    let ids = series.episodes.map(\.id)
    let reversed = Array(ids.reversed())
    let scrambled = [ids[2], ids[0], ids[3], ids[1]]

    let inserted = try await repo.podcastEpisodes(ids)
    #expect(inserted.map(\.id) == ids)

    let reversedFetch = try await repo.podcastEpisodes(reversed)
    #expect(reversedFetch.map(\.id) == reversed)

    let scrambledFetch = try await repo.podcastEpisodes(scrambled)
    #expect(scrambledFetch.map(\.id) == scrambled)
  }

  @Test("that podcastEpisode can be queried by MediaGUID")
  func testPodcastEpisodeQueryByMediaGUID() async throws {
    let guid = GUID("test-podcast-episode-guid")
    let mediaURL = MediaURL(URL.valid())
    let mediaGUID = MediaGUID(guid: guid, mediaURL: mediaURL)

    let unsavedPodcast = try Create.unsavedPodcast(title: "Test Podcast")
    let unsavedEpisode = try Create.unsavedEpisode(
      guid: guid,
      mediaURL: mediaURL,
      title: "Test Episode"
    )

    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [unsavedEpisode]
      )
    )

    let insertedEpisode = try #require(podcastSeries.episodes.first)

    // Query by (MediaGUID, feedURL) should match query by ID
    let podcastEpisodeByGUID = try await repo.podcastEpisode(
      mediaGUID,
      feedURL: podcastSeries.podcast.feedURL
    )
    let podcastEpisodeByID = try await repo.podcastEpisode(insertedEpisode.id)

    #expect(podcastEpisodeByGUID != nil)
    #expect(podcastEpisodeByID != nil)
    #expect(podcastEpisodeByGUID?.id == podcastEpisodeByID?.id)
    #expect(podcastEpisodeByGUID?.episode.guid == guid)
    #expect(podcastEpisodeByGUID?.episode.mediaURL == mediaURL)
    #expect(podcastEpisodeByGUID?.episode.title == "Test Episode")
    #expect(podcastEpisodeByGUID?.podcast.title == "Test Podcast")
  }

  @Test("that podcastEpisode query by MediaGUID returns nil for non-existent episode")
  func testPodcastEpisodeQueryByMediaGUIDNonExistent() async throws {
    let nonExistentMediaGUID = MediaGUID(
      guid: GUID("non-existent-podcast-episode-guid"),
      mediaURL: MediaURL(URL.valid())
    )

    let podcastEpisode = try await repo.podcastEpisode(
      nonExistentMediaGUID,
      feedURL: FeedURL(URL.valid())
    )
    #expect(podcastEpisode == nil)
  }

  @Test("that MediaGUID queries are consistent across multiple episodes")
  func testMediaGUIDQueriesConsistency() async throws {
    let unsavedPodcast = try Create.unsavedPodcast()

    let episode1GUID = GUID("episode-1")
    let episode1Media = MediaURL(URL.valid())
    let episode1MediaGUID = MediaGUID(guid: episode1GUID, mediaURL: episode1Media)

    let episode2GUID = GUID("episode-2")
    let episode2Media = MediaURL(URL.valid())
    let episode2MediaGUID = MediaGUID(guid: episode2GUID, mediaURL: episode2Media)

    let unsavedEpisode1 = try Create.unsavedEpisode(
      guid: episode1GUID,
      mediaURL: episode1Media,
      title: "Episode 1"
    )
    let unsavedEpisode2 = try Create.unsavedEpisode(
      guid: episode2GUID,
      mediaURL: episode2Media,
      title: "Episode 2"
    )

    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [unsavedEpisode1, unsavedEpisode2]
      )
    )
    let feedURL = podcastSeries.podcast.feedURL

    // Each MediaGUID resolves to the correct episode within its podcast
    let found1 = try await repo.podcastEpisode(episode1MediaGUID, feedURL: feedURL)
    let found2 = try await repo.podcastEpisode(episode2MediaGUID, feedURL: feedURL)

    #expect(found1 != nil)
    #expect(found2 != nil)
    #expect(found1?.episode.title == "Episode 1")
    #expect(found2?.episode.title == "Episode 2")
    #expect(found1?.episode.guid == episode1GUID)
    #expect(found2?.episode.guid == episode2GUID)
    #expect(found1?.episode.mediaURL == episode1Media)
    #expect(found2?.episode.mediaURL == episode2Media)
  }

  @Test("update and fetch episode downloading flag")
  func updateAndFetchDownloading() async throws {
    let (one, _) = try await Create.twoPodcastEpisodes()

    #expect(try await repo.episode(one.id)?.downloading == false)

    let setTrue = try await repo.updateDownloading(one.id, downloading: true)
    #expect(setTrue)
    #expect(try await repo.episode(one.id)?.downloading == true)

    let setFalse = try await repo.updateDownloading(one.id, downloading: false)
    #expect(setFalse)
    #expect(try await repo.episode(one.id)?.downloading == false)
  }

  // MARK: - Batch podcastEpisodes

  @Test("podcastEpisodes([]) returns empty array")
  func podcastEpisodesBatchEmpty() async throws {
    let results = try await repo.podcastEpisodes([])
    #expect(results.isEmpty)
  }

  @Test("podcastEpisodes returns all requested episodes with their podcasts")
  func podcastEpisodesBatchReturnsAll() async throws {
    let unsavedPodcast = try Create.unsavedPodcast(title: "Batch Podcast")
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [
          try Create.unsavedEpisode(guid: "batch-1", title: "Episode 1"),
          try Create.unsavedEpisode(guid: "batch-2", title: "Episode 2"),
          try Create.unsavedEpisode(guid: "batch-3", title: "Episode 3"),
        ]
      )
    )

    let allIDs = podcastSeries.episodes.map(\.id)
    let results = try await repo.podcastEpisodes(allIDs)

    #expect(results.count == 3)
    #expect(Set(results.map(\.id)) == Set(allIDs))
    for result in results {
      #expect(result.podcast.title == "Batch Podcast")
    }
  }

  @Test("podcastEpisodes skips non-existent IDs without error")
  func podcastEpisodesBatchSkipsNonExistent() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let nonExistentID = Episode.ID(rawValue: 999_999)

    let results = try await repo.podcastEpisodes([podcastEpisode.id, nonExistentID])

    #expect(results.count == 1)
    #expect(results[0].id == podcastEpisode.id)
  }

  @Test("podcastEpisodes returns episodes from multiple podcasts")
  func podcastEpisodesBatchAcrossPodcasts() async throws {
    let series1 = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(title: "Podcast A"),
        unsavedEpisodes: [try Create.unsavedEpisode(guid: "a-1", title: "A Episode")]
      )
    )
    let series2 = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(title: "Podcast B"),
        unsavedEpisodes: [try Create.unsavedEpisode(guid: "b-1", title: "B Episode")]
      )
    )

    let results = try await repo.podcastEpisodes([
      series1.episodes[0].id,
      series2.episodes[0].id,
    ])

    #expect(results.count == 2)
    let titles = Set(results.map(\.podcast.title))
    #expect(titles == Set(["Podcast A", "Podcast B"]))
  }

  // MARK: - episodesMatching

  @Test("episodesMatching returns empty when both guids and mediaURLs are empty")
  func episodesMatchingEmptyInputs() async throws {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )

    let results = try await repo.episodesMatching(
      podcastID: series.podcast.id,
      guids: [],
      mediaURLs: []
    )
    #expect(results.isEmpty)
  }

  @Test("episodesMatching returns matches by guid only when mediaURLs is empty")
  func episodesMatchingByGUIDOnly() async throws {
    let targetA = try Create.unsavedEpisode(guid: "guid-a")
    let targetB = try Create.unsavedEpisode(guid: "guid-b")
    let other = try Create.unsavedEpisode(guid: "guid-c")
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [targetA, targetB, other]
      )
    )

    let results = try await repo.episodesMatching(
      podcastID: series.podcast.id,
      guids: [targetA.guid, targetB.guid, "missing-guid"],
      mediaURLs: []
    )

    #expect(Set(results.map(\.guid)) == Set([targetA.guid, targetB.guid]))
  }

  @Test("episodesMatching returns matches by mediaURL only when guids is empty")
  func episodesMatchingByMediaURLOnly() async throws {
    let urlA = MediaURL(URL.valid("https://example.com/a.mp3"))
    let urlB = MediaURL(URL.valid("https://example.com/b.mp3"))
    let targetA = try Create.unsavedEpisode(mediaURL: urlA)
    let targetB = try Create.unsavedEpisode(mediaURL: urlB)
    let other = try Create.unsavedEpisode()
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [targetA, targetB, other]
      )
    )

    let results = try await repo.episodesMatching(
      podcastID: series.podcast.id,
      guids: [],
      mediaURLs: [urlA, urlB, MediaURL(URL.valid("https://example.com/missing.mp3"))]
    )

    #expect(Set(results.map(\.mediaURL)) == Set([urlA, urlB]))
  }

  @Test("episodesMatching unions guid and mediaURL matches")
  func episodesMatchingUnionsBothCriteria() async throws {
    let guidMatch = try Create.unsavedEpisode(guid: "by-guid")
    let urlMatchURL = MediaURL(URL.valid("https://example.com/by-url.mp3"))
    let urlMatch = try Create.unsavedEpisode(mediaURL: urlMatchURL)
    let neither = try Create.unsavedEpisode()
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [guidMatch, urlMatch, neither]
      )
    )

    let results = try await repo.episodesMatching(
      podcastID: series.podcast.id,
      guids: [guidMatch.guid],
      mediaURLs: [urlMatchURL]
    )

    #expect(Set(results.map(\.guid)) == Set([guidMatch.guid, urlMatch.guid]))
  }

  @Test("episodesMatching returns a single row when an episode matches both criteria")
  func episodesMatchingDeduplicatesDoubleMatch() async throws {
    let doubleURL = MediaURL(URL.valid("https://example.com/double.mp3"))
    let double = try Create.unsavedEpisode(guid: "double", mediaURL: doubleURL)
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [double]
      )
    )

    let results = try await repo.episodesMatching(
      podcastID: series.podcast.id,
      guids: [double.guid],
      mediaURLs: [doubleURL]
    )

    #expect(results.count == 1)
    #expect(results.first?.guid == double.guid)
  }

  @Test("episodesMatching excludes matches from other podcasts")
  func episodesMatchingScopesToPodcastID() async throws {
    // Schema enforces UNIQUE(guid, mediaURL) globally, so cross-podcast
    // collisions can only reuse one of the two columns. Reuse the guid.
    let sharedGUID: GUID = "shared-guid"
    let targetSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(title: "Target"),
        unsavedEpisodes: [
          try Create.unsavedEpisode(
            guid: sharedGUID,
            mediaURL: MediaURL(URL.valid("https://example.com/target.mp3"))
          )
        ]
      )
    )
    _ = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(title: "Other"),
        unsavedEpisodes: [
          try Create.unsavedEpisode(
            guid: sharedGUID,
            mediaURL: MediaURL(URL.valid("https://example.com/other.mp3"))
          )
        ]
      )
    )

    let results = try await repo.episodesMatching(
      podcastID: targetSeries.podcast.id,
      guids: [sharedGUID],
      mediaURLs: []
    )

    #expect(results.count == 1)
    #expect(results.first?.podcastId == targetSeries.podcast.id)
  }

  @Test("episodesMatching returns empty when nothing matches in the podcast")
  func episodesMatchingNoMatches() async throws {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode(guid: "present")]
      )
    )

    let results = try await repo.episodesMatching(
      podcastID: series.podcast.id,
      guids: ["absent"],
      mediaURLs: [MediaURL(URL.valid("https://example.com/absent.mp3"))]
    )

    #expect(results.isEmpty)
  }
}
