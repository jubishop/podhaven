// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import PodHavenData
import PodHavenKitTesting
import Tagged
import Testing

#if canImport(UIKit)
import UIKit
#endif

@Suite("of Observatory onDeck tests", .container)
actor ObservatoryOnDeckTests {
  @DynamicInjected(\.observatory) private var observatory
  @DynamicInjected(\.repo) private var repo

  @Test("onDeck() returns correct OnDeck for an existing episode")
  func testOnDeckBasicFetch() async throws {
    let podcastImage = URL.valid()
    let episodeImage = URL.valid()
    let pubDate = 10.minutesAgo
    let duration = CMTime.seconds(300)
    let unsavedPodcast = try Create.unsavedPodcast(image: podcastImage)
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [
          try Create.unsavedEpisode(
            title: "Test Episode",
            pubDate: pubDate,
            duration: duration,
            image: episodeImage
          )
        ]
      )
    )

    let episode = series.episodes[0]
    let onDeck = try await observatory.onDeck(episode.id).get()

    let unwrapped = try #require(onDeck)
    #expect(unwrapped.id == episode.id)
    #expect(unwrapped.title == "Test Episode")
    #expect(unwrapped.pubDate.approximatelyEquals(pubDate))
    #expect(unwrapped.duration == duration)
    #expect(unwrapped.image == episodeImage)
    #expect(unwrapped.podcastImage == podcastImage)
    #expect(unwrapped.podcastTitle == unsavedPodcast.title)
    #expect(unwrapped.feedURL == unsavedPodcast.feedURL)
    #expect(unwrapped.currentTime == .zero)
    #if canImport(UIKit)
    #expect(unwrapped.artwork == nil)
    #endif
  }

  @Test("onDeck() returns nil for a non-existing episode")
  func testOnDeckNonExisting() async throws {
    let onDeck = try await observatory.onDeck(Episode.ID(rawValue: 999)).get()
    #expect(onDeck == nil)
  }

  @Test("init(row:) populates all fields from database")
  func testRowInitAllFields() async throws {
    let podcastImage = URL.valid()
    let episodeImage = URL.valid()
    let feedURL = FeedURL(URL.valid())
    let pubDate = 10.minutesAgo
    let finishDate = 5.minutesAgo
    let duration = CMTime.seconds(3600)
    let description = "0:00 Intro\n5:00 Chapter One\n30:00 Chapter Two"

    let unsavedPodcast = try Create.unsavedPodcast(
      feedURL: feedURL,
      image: podcastImage,
      defaultPlaybackRate: 1.5
    )
    let unsavedEpisode = try Create.unsavedEpisode(
      title: "Row Init Episode",
      pubDate: pubDate,
      duration: duration,
      description: description,
      image: episodeImage,
      finishDate: finishDate,
      currentTime: CMTime.seconds(120),
      queueOrder: 3,
      queueDate: Date(),
      cachedFilename: "test.mp3",
      saveInCache: true
    )
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [unsavedEpisode]
      )
    )

    let episode = series.episodes[0]
    let onDeck = try #require(try await observatory.onDeck(episode.id).get())

    // Episode fields
    #expect(onDeck.id == episode.id)
    #expect(onDeck.mediaURL == unsavedEpisode.mediaURL)
    #expect(onDeck.title == "Row Init Episode")
    #expect(onDeck.pubDate.approximatelyEquals(pubDate))
    #expect(onDeck.duration == duration)
    let unwrappedFinish = try #require(onDeck.finishDate)
    #expect(unwrappedFinish.approximatelyEquals(finishDate))
    #expect(onDeck.queueOrder == 3)
    #expect(onDeck.cacheStatus == .cached)
    #expect(onDeck.saveInCache == true)

    // Podcast fields
    #expect(onDeck.podcastImage == podcastImage)
    #expect(onDeck.podcastTitle == unsavedPodcast.title)
    #expect(onDeck.feedURL == feedURL)
    #expect(onDeck.defaultPlaybackRate == 1.5)

    // Computed fields
    #expect(onDeck.image == episodeImage)
    #expect(onDeck.mediaGUID.guid == unsavedEpisode.guid)
    #expect(onDeck.mediaGUID.mediaURL == unsavedEpisode.mediaURL)
    #expect(onDeck.chapters?.count == 2)

    // In-memory fields are not read from the DB row
    #if canImport(UIKit)
    #expect(onDeck.artwork == nil)
    #endif
    #expect(onDeck.currentTime == .zero)
  }

  @Test("init(from:) populates all fields from PodcastEpisode")
  func testConvenienceInitAllFields() async throws {
    let podcastImage = URL.valid()
    let episodeImage = URL.valid()
    let feedURL = FeedURL(URL.valid())
    let pubDate = 10.minutesAgo
    let finishDate = 5.minutesAgo
    let duration = CMTime.seconds(3600)
    let description = "0:00 Intro\n5:00 Chapter One\n30:00 Chapter Two"

    let unsavedPodcast = try Create.unsavedPodcast(
      feedURL: feedURL,
      image: podcastImage,
      defaultPlaybackRate: 1.5
    )
    let unsavedEpisode = try Create.unsavedEpisode(
      title: "Convenience Init Episode",
      pubDate: pubDate,
      duration: duration,
      description: description,
      image: episodeImage,
      finishDate: finishDate,
      currentTime: CMTime.seconds(45),
      queueOrder: 2,
      queueDate: Date(),
      cachedFilename: "cached.mp3",
      saveInCache: true
    )
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [unsavedEpisode]
      )
    )

    let episode = series.episodes[0]
    let podcastEpisode = try #require(try await repo.podcastEpisode(episode.id))
    let onDeck = OnDeck(from: podcastEpisode)

    // Episode fields
    #expect(onDeck.id == podcastEpisode.id)
    #expect(onDeck.mediaURL == podcastEpisode.episode.unsaved.mediaURL)
    #expect(onDeck.title == podcastEpisode.title)
    #expect(onDeck.pubDate == podcastEpisode.pubDate)
    #expect(onDeck.duration == podcastEpisode.duration)
    #expect(onDeck.finishDate == podcastEpisode.finishDate)
    #expect(onDeck.queueOrder == podcastEpisode.queueOrder)
    #expect(onDeck.cacheStatus == podcastEpisode.cacheStatus)
    #expect(onDeck.saveInCache == podcastEpisode.saveInCache)

    // Podcast fields
    #expect(onDeck.podcastImage == podcastEpisode.podcastImage)
    #expect(onDeck.podcastTitle == podcastEpisode.podcastTitle)
    #expect(onDeck.feedURL == podcastEpisode.feedURL)
    #expect(onDeck.defaultPlaybackRate == podcastEpisode.podcast.defaultPlaybackRate)

    // Computed fields
    #expect(onDeck.image == podcastEpisode.image)
    #expect(onDeck.mediaGUID == podcastEpisode.mediaGUID)
    #expect(onDeck.chapters == podcastEpisode.chapters)

    // currentTime should come from PodcastEpisode, artwork always starts nil
    #expect(onDeck.currentTime == podcastEpisode.currentTime)
    #expect(onDeck.currentTime == CMTime.seconds(45))
    #if canImport(UIKit)
    #expect(onDeck.artwork == nil)
    #endif
  }

  @Test("equality and hash track currentTime but ignore artwork and maxPlaybackTime")
  func testEqualityTracksCurrentTime() async throws {
    let (episode, _, _) = try await Create.threePodcastEpisodes()
    let podcastEpisode = try #require(try await repo.podcastEpisode(episode.id))

    let base = OnDeck(from: podcastEpisode)

    // artwork and maxPlaybackTime stay out of equality: loading artwork or
    // advancing the in-memory peak doesn't change the rendered list row.
    var sameRow = base
    #if canImport(UIKit)
    sameRow.artwork = UIImage()
    #endif
    sameRow.maxPlaybackTime = CMTime.seconds(99)
    #expect(base == sameRow)
    #expect(base.hashValue == sameRow.hashValue)

    // currentTime is part of equality so SwiftUI re-renders the now-playing
    // row (progress + time-remaining) as playback advances.
    var advanced = base
    advanced.currentTime = CMTime.seconds(99)
    #expect(base != advanced)
  }

  @Test("OnDeck.request tracks only the columns OnDeck reads from each table")
  func testOnDeckTrackedRegion() async throws {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )
    let episodeID = series.episodes[0].id
    let db = repo.db

    let region = try await db.read { db in
      try OnDeck.request(for: episodeID).databaseRegion(db)
    }

    // Episode columns OnDeck does NOT read must not trigger the observation
    // (podcastId is tracked because GRDB needs it for the podcast JOIN condition)
    for column in ["currentTime", "link", "queueDate", "creationDate"] {
      #expect(
        !region.isModified(
          byEventsOfKind: .update(tableName: "episode", columnNames: [column])
        ),
        "Region should not track episode column: \(column)"
      )
    }

    // Podcast columns OnDeck does NOT read must not trigger the observation
    for column in [
      "description", "subscriptionDate", "lastUpdate", "notifyNewEpisodes",
      "queueAllEpisodes", "cacheAllEpisodes", "iTunesID", "link",
    ] {
      #expect(
        !region.isModified(
          byEventsOfKind: .update(tableName: "podcast", columnNames: [column])
        ),
        "Region should not track podcast column: \(column)"
      )
    }

    // Episode columns OnDeck DOES read must trigger the observation
    for column in [
      "id", "guid", "mediaURL", "title", "pubDate", "duration", "description",
      "image", "finishDate", "queueOrder", "saveInCache", "cachedFilename", "downloading",
      "podcastId",
    ] {
      #expect(
        region.isModified(
          byEventsOfKind: .update(tableName: "episode", columnNames: [column])
        ),
        "Region should track episode column: \(column)"
      )
    }

    // Podcast columns OnDeck DOES read must trigger the observation
    // (id is tracked because GRDB needs it for the JOIN condition)
    for column in ["image", "title", "feedURL", "defaultPlaybackRate", "id"] {
      #expect(
        region.isModified(
          byEventsOfKind: .update(tableName: "podcast", columnNames: [column])
        ),
        "Region should track podcast column: \(column)"
      )
    }
  }

  @Test("onDeck() does not trigger on currentTime-only changes")
  func testOnDeckCurrentTimeDeduplication() async throws {
    let (episode, _, _) = try await Create.threePodcastEpisodes()

    let updateCount = Counter()

    let task = Task {
      do {
        for try await _ in observatory.onDeck(episode.id) {
          await updateCount.increment()
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }

    // Wait for initial emission
    try await updateCount.wait(for: 1)

    // currentTime changes should NOT cause new emissions
    _ = try await repo.updateCurrentTime(episode.id, currentTime: CMTime.seconds(30))
    _ = try await repo.updateCurrentTime(episode.id, currentTime: CMTime.seconds(60))
    _ = try await repo.updateCurrentTime(episode.id, currentTime: CMTime.seconds(90))

    // Counter should still be at 1 after currentTime-only changes
    try await Wait.until(
      maxAttempts: 50,
      { await updateCount.maxValue == 1 },
      { "Expected maxValue to remain 1, got \(await updateCount.maxValue)" }
    )
  }

  @Test("onDeck() triggers on relevant column changes")
  func testOnDeckRelevantChanges() async throws {
    let (episode, _, _) = try await Create.threePodcastEpisodes()

    let updateCount = Counter()

    let task = Task {
      do {
        for try await _ in observatory.onDeck(episode.id) {
          await updateCount.increment()
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }

    // Wait for initial emission
    try await updateCount.wait(for: 1)

    // markFinished changes finishDate, which IS a tracked column
    _ = try await repo.markFinished(episode.id)
    try await updateCount.wait(for: 2)
  }

  @Test("onDeck() emits nil when episode is deleted")
  func testOnDeckEpisodeDeletion() async throws {
    let (episode, _, _) = try await Create.threePodcastEpisodes()

    let receivedNonNil = ActorContainer<Bool>()
    let receivedNil = ActorContainer<Bool>()

    let task = Task {
      do {
        for try await onDeck in observatory.onDeck(episode.id) {
          if onDeck != nil {
            await receivedNonNil.set(true)
          } else {
            await receivedNil.set(true)
          }
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }

    // Wait for initial non-nil emission
    try await receivedNonNil.waitForItem()

    // Delete the episode's podcast (cascades to episode)
    try await repo.deleteStoredPodcasts([episode.episode.podcastID])

    // Should emit nil
    try await receivedNil.waitForItem()
  }
}
