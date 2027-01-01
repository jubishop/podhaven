// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import PodHavenKit
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

@Suite("of Episode persistence tests", .container)
class EpisodePersistenceTests {
  @DynamicInjected(\.appDB) private var appDB
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.repo) private var repo

  @Test("that AppDB writer logs the transaction lifecycle")
  func appDBWriteLogsLifecycle() async throws {
    try await LogCapture.withSink { sink in
      try await repo.insertSeries(
        UnsavedPodcastSeries(
          unsavedPodcast: try Create.unsavedPodcast(),
          unsavedEpisodes: [try Create.unsavedEpisode()]
        )
      )

      let messages = sink.captured().map(\.message)
      #expect(
        messages.contains {
          $0.contains("db write requested:") && $0.contains("insertSeries")
        }
      )
      #expect(
        messages.contains {
          $0.contains("db write acquired:") && $0.contains("insertSeries")
        }
      )
      #expect(
        messages.contains {
          $0.contains("db write completed:") && $0.contains("insertSeries")
        }
      )
    }
  }

  @Test("that episodes are created and fetched in the right order")
  func createSeveralEpisodes() async throws {
    let url = URL.valid()
    let unsavedPodcast = try Create.unsavedPodcast(feedURL: FeedURL(url))

    let newestUnsavedEpisode = try Create.unsavedEpisode()
    let oldUnsavedEpisode = try Create.unsavedEpisode(pubDate: 10.minutesAgo)
    let middleUnsavedEpisode = try Create.unsavedEpisode(pubDate: 5.minutesAgo)
    let ancientUnsavedEpisode = try Create.unsavedEpisode(pubDate: 1000.minutesAgo)

    try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [
          middleUnsavedEpisode,
          ancientUnsavedEpisode,
          oldUnsavedEpisode,
          newestUnsavedEpisode,
        ]
      )
    )

    let podcastSeries = try #require(
      try await repo.db.read { db in
        try Podcast
          .filter { $0.feedURL == url }
          .including(all: Podcast.episodes)
          .asRequest(of: PodcastSeries.self)
          .fetchOne(db)
      }
    )
    #expect(
      podcastSeries.episodes.elements
        == podcastSeries.episodes.sorted { $0.pubDate > $1.pubDate }
    )
  }

  @Test("that episode GUID can be updated")
  func guidUpdateAllowed() async throws {
    let unsavedPodcast = try Create.unsavedPodcast()
    let unsavedEpisode = try Create.unsavedEpisode(guid: GUID("original-guid"))
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [unsavedEpisode]
      )
    )

    let episode = try #require(podcastSeries.episodes.first)

    let updatedGUID: GUID = GUID(String.random())
    _ = try await self.appDB.unsafeTestDB.write { db in
      try Episode
        .withID(episode.id)
        .updateAll(db, Episode.Columns.guid.set(to: updatedGUID))
    }

    let updatedEpisode: Episode? = try await repo.episode(episode.id)
    #expect(updatedEpisode?.guid == updatedGUID)
  }

  @Test("that episodes can persist currentTime")
  func persistCurrentTime() async throws {
    let guid = GUID("guid")
    let cmTime = CMTime.seconds(30)

    let unsavedPodcast = try Create.unsavedPodcast()
    let unsavedEpisode = try Create.unsavedEpisode(guid: guid, currentTime: cmTime)
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [unsavedEpisode]
      )
    )
    let podcast = podcastSeries.podcast

    let episode = try #require(
      try await repo.db.read { db in
        try Episode.fetchOne(db, key: ["guid": guid, "podcastId": podcast.id])
      }
    )
    #expect(episode.currentTime == cmTime)

    let newCMTime = CMTime.seconds(60)
    try await repo.updateCurrentTime(episode.id, currentTime: newCMTime)

    let updatedEpisode = try #require(
      try await repo.db.read { db in
        try Episode.fetchOne(db, id: episode.id)
      }
    )
    #expect(updatedEpisode.currentTime == newCMTime)
  }

  @Test("that updateCurrentTime advances maxPlaybackTime but never regresses it")
  func maxPlaybackTimeTracksFurthestReached() async throws {
    let unsavedPodcast = try Create.unsavedPodcast()
    let unsavedEpisode = try Create.unsavedEpisode()
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [unsavedEpisode]
      )
    )
    let episode = try #require(podcastSeries.episodes.first)
    #expect(episode.maxPlaybackTime == .zero)

    // Advancing forward lifts both currentTime and maxPlaybackTime.
    try await repo.updateCurrentTime(episode.id, currentTime: CMTime.seconds(120))
    var fetched = try #require(try await repo.episode(episode.id))
    #expect(fetched.currentTime == CMTime.seconds(120))
    #expect(fetched.maxPlaybackTime == CMTime.seconds(120))

    // Seeking backward moves currentTime but leaves maxPlaybackTime at the peak.
    try await repo.updateCurrentTime(episode.id, currentTime: CMTime.seconds(45))
    fetched = try #require(try await repo.episode(episode.id))
    #expect(fetched.currentTime == CMTime.seconds(45))
    #expect(fetched.maxPlaybackTime == CMTime.seconds(120))

    // Advancing past the prior peak lifts maxPlaybackTime again.
    try await repo.updateCurrentTime(episode.id, currentTime: CMTime.seconds(200))
    fetched = try #require(try await repo.episode(episode.id))
    #expect(fetched.currentTime == CMTime.seconds(200))
    #expect(fetched.maxPlaybackTime == CMTime.seconds(200))
  }

  @Test("that markFinished zeroes both currentTime and maxPlaybackTime")
  func markFinishedResetsMaxPlaybackTime() async throws {
    let unsavedPodcast = try Create.unsavedPodcast()
    let unsavedEpisode = try Create.unsavedEpisode()
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [unsavedEpisode]
      )
    )
    let episode = try #require(podcastSeries.episodes.first)

    try await repo.updateCurrentTime(episode.id, currentTime: CMTime.seconds(300))
    try await repo.markFinished(episode.id)

    let finished = try #require(try await repo.episode(episode.id))
    #expect(finished.currentTime == .zero)
    #expect(finished.maxPlaybackTime == .zero)
    #expect(finished.finishDate != nil)
  }

  @Test("that markFinished keeps an existing finishDate and dates the rest from the date provider")
  func markFinishedKeepsExistingFinishDate() async throws {
    let earlierFinishDate = 2.daysAgo
    let now = 1.hoursAgo
    Container.shared.fakeDate().freeze(at: now)
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [
          try Create.unsavedEpisode(finishDate: earlierFinishDate),
          try Create.unsavedEpisode(),
        ]
      )
    )
    let finishedEpisode = try #require(podcastSeries.episodes.first)
    let unfinishedEpisode = try #require(podcastSeries.episodes.last)

    try await repo.markFinished([finishedEpisode.id, unfinishedEpisode.id])

    let refinished = try #require(try await repo.episode(finishedEpisode.id))
    #expect(
      try #require(refinished.finishDate)
        .approximatelyEquals(earlierFinishDate, accuracy: .seconds(1))
    )
    let newlyFinished = try #require(try await repo.episode(unfinishedEpisode.id))
    #expect(try #require(newlyFinished.finishDate).approximatelyEquals(now, accuracy: .seconds(1)))
  }

  @Test("that episodes can persist duration")
  func persistDuration() async throws {
    let guid = GUID("guid")
    let cmTime = CMTime.seconds(30)

    let unsavedPodcast = try Create.unsavedPodcast()
    let unsavedEpisode = try Create.unsavedEpisode(guid: guid, duration: cmTime)
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [unsavedEpisode]
      )
    )
    let podcast = podcastSeries.podcast

    let episode = try #require(
      try await repo.db.read { db in
        try Episode.fetchOne(db, key: ["guid": guid, "podcastId": podcast.id])
      }
    )
    #expect(episode.duration == cmTime)

    let newCMTime = CMTime.seconds(60)
    try await repo.updateDuration(episode.id, duration: newCMTime)

    let updatedEpisode = try #require(
      try await repo.db.read { db in
        try Episode.fetchOne(db, id: episode.id)
      }
    )
    #expect(updatedEpisode.duration == newCMTime)
  }

  @Test("that episodes can persist cachedFilename")
  func persistCachedFilename() async throws {
    let guid = GUID("guid")
    let initialCachedFilename = "initial-cache.mp3"

    let unsavedPodcast = try Create.unsavedPodcast()
    let unsavedEpisode = try Create.unsavedEpisode(
      guid: guid,
      cachedFilename: initialCachedFilename
    )
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [unsavedEpisode]
      )
    )
    let podcast = podcastSeries.podcast

    let episode = try #require(
      try await repo.db.read { db in
        try Episode.fetchOne(db, key: ["guid": guid, "podcastId": podcast.id])
      }
    )
    #expect(episode.cachedURL == CacheManager.resolveCachedFilepath(for: initialCachedFilename))

    let newCachedFilename = "new-cache.mp3"
    try await repo.updateCachedFilename(episode.id, cachedFilename: newCachedFilename)

    let updatedEpisode = try #require(
      try await repo.db.read { db in
        try Episode.fetchOne(db, id: episode.id)
      }
    )
    #expect(
      updatedEpisode.cachedURL == CacheManager.resolveCachedFilepath(for: newCachedFilename)
    )

    // Test clearing the cached filename (setting to nil)
    try await repo.updateCachedFilename(episode.id, cachedFilename: nil)

    let clearedEpisode = try #require(
      try await repo.db.read { db in
        try Episode.fetchOne(db, id: episode.id)
      }
    )
    #expect(clearedEpisode.cachedURL == nil)
  }

  @Test("that episodes can persist saveInCache")
  func persistSaveInCache() async throws {
    let guid = GUID("guid")

    let unsavedPodcast = try Create.unsavedPodcast()
    let unsavedEpisode = try Create.unsavedEpisode(guid: guid, saveInCache: false)
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [unsavedEpisode]
      )
    )
    let podcast = podcastSeries.podcast

    let episode = try #require(
      try await repo.db.read { db in
        try Episode.fetchOne(db, key: ["guid": guid, "podcastId": podcast.id])
      }
    )
    #expect(episode.saveInCache == false)

    try await repo.updateSaveInCache(episode.id, saveInCache: true)

    let updatedEpisode = try #require(
      try await repo.db.read { db in
        try Episode.fetchOne(db, id: episode.id)
      }
    )
    #expect(updatedEpisode.saveInCache == true)

    try await repo.updateSaveInCache(episode.id, saveInCache: false)

    let reUpdatedEpisode = try #require(
      try await repo.db.read { db in
        try Episode.fetchOne(db, id: episode.id)
      }
    )
    #expect(reUpdatedEpisode.saveInCache == false)
  }

  @Test("updateSaveInCache(_:saveInCache:) updates many episodes in one transaction")
  func bulkUpdateSaveInCache() async throws {
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [
          try Create.unsavedEpisode(guid: "ep-a", saveInCache: false),
          try Create.unsavedEpisode(guid: "ep-b", saveInCache: false),
          try Create.unsavedEpisode(guid: "ep-c", saveInCache: false),
        ]
      )
    )
    let ids = podcastSeries.episodes.map(\.id)
    #expect(podcastSeries.episodes.allSatisfy { $0.saveInCache == false })

    let updated = try await repo.updateSaveInCache(ids, saveInCache: true)
    #expect(updated == ids.count)

    for id in ids {
      let episode = try #require(try await repo.episode(id))
      #expect(episode.saveInCache == true)
    }

    let cleared = try await repo.updateSaveInCache(ids, saveInCache: false)
    #expect(cleared == ids.count)

    for id in ids {
      let episode = try #require(try await repo.episode(id))
      #expect(episode.saveInCache == false)
    }

    let emptyResult = try await repo.updateSaveInCache([], saveInCache: true)
    #expect(emptyResult == 0)
  }

  @Test("that an episode can be marked finished")
  func markEpisodeFinished() async throws {
    let unsavedPodcast = try Create.unsavedPodcast()
    let unsavedEpisode = try Create.unsavedEpisode(currentTime: CMTime.seconds(60))
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [unsavedEpisode]
      )
    )

    let episode = try #require(podcastSeries.episodes.first)
    #expect(episode.finished == false)
    #expect(episode.currentTime == CMTime.seconds(60))
    try await repo.markFinished(episode.id)

    let finishedEpisode = try #require(try await repo.episode(episode.id))
    #expect(finishedEpisode.finished == true)
    #expect(finishedEpisode.currentTime == CMTime.zero)
  }

  @Test("that multiple episodes can be marked finished")
  func markEpisodesFinished() async throws {
    let unsavedPodcast = try Create.unsavedPodcast()
    let unsavedEpisode1 = try Create.unsavedEpisode(currentTime: CMTime.seconds(60))
    let unsavedEpisode2 = try Create.unsavedEpisode(currentTime: CMTime.seconds(120))
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [unsavedEpisode1, unsavedEpisode2]
      )
    )

    let episodes = podcastSeries.episodes
    #expect(episodes.count == 2)
    #expect(episodes.allSatisfy { $0.finished == false })
    #expect(episodes.allSatisfy { $0.currentTime > CMTime.zero })
    try await repo.markFinished(episodes.map(\.id))

    for episode in episodes {
      let finishedEpisode = try #require(try await repo.episode(episode.id))
      #expect(finishedEpisode.finished == true)
      #expect(finishedEpisode.currentTime == CMTime.zero)
    }
  }

  @Test("that insertSeries adds creationDates")
  func testInsertSeriesCreationDate() async throws {
    let unsavedPodcast = try Create.unsavedPodcast()
    let unsavedEpisodes = try [Create.unsavedEpisode(), Create.unsavedEpisode()]

    let start = Date()
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(unsavedPodcast: unsavedPodcast, unsavedEpisodes: unsavedEpisodes)
    )
    let end = Date()
    let lowerBound = Date(timeIntervalSince1970: start.timeIntervalSince1970.rounded(.down))
    let upperBound = Date(timeIntervalSince1970: end.timeIntervalSince1970.rounded(.up))

    #expect(
      series.podcast.creationDate >= lowerBound && series.podcast.creationDate <= upperBound,
      """
      Podcast creationDate \(series.podcast.creationDate) outside \
      insertSeries window [\(lowerBound), \(upperBound)]
      """
    )
    for episode in series.episodes {
      #expect(
        episode.creationDate >= lowerBound && episode.creationDate <= upperBound,
        """
        Episode '\(episode.title)' creationDate \(episode.creationDate) outside \
        insertSeries window [\(lowerBound), \(upperBound)]
        """
      )
    }
  }

  @Test("toOriginalUnsavedEpisode resets all user-generated fields")
  func toOriginalUnsavedEpisodeResetsUserFields() throws {
    let unsavedEpisode = try Create.unsavedEpisode(
      currentTime: CMTime.seconds(120),
      maxPlaybackTime: CMTime.seconds(240),
      queueOrder: 5,
      queueDate: Date(),
      cachedFilename: "cached.mp3"
    )

    let original = try unsavedEpisode.toOriginalUnsavedEpisode()

    #expect(original.finishDate == nil)
    #expect(original.currentTime == .zero)
    #expect(original.maxPlaybackTime == .zero)
    #expect(original.queueOrder == nil)
    #expect(original.queueDate == nil)
    #expect(original.cachedURL == nil)
    #expect(!original.downloading)

    // Feed fields should be preserved
    #expect(original.guid == unsavedEpisode.guid)
    #expect(original.mediaURL == unsavedEpisode.mediaURL)
    #expect(original.title == unsavedEpisode.title)
    #expect(original.pubDate == unsavedEpisode.pubDate)
    #expect(original.duration == unsavedEpisode.duration)
    #expect(original.description == unsavedEpisode.description)
    #expect(original.link == unsavedEpisode.link)
    #expect(original.image == unsavedEpisode.image)
  }

  @Test("that insertSeries allows the same guid and mediaURL across podcasts")
  func insertDuplicateEpisodesAcrossFeedsAllowed() async throws {
    let sharedGUID = GUID("shared-guid")
    let sharedMediaURL = MediaURL(URL.valid())
    let sharedEpisode = try Create.unsavedEpisode(guid: sharedGUID, mediaURL: sharedMediaURL)

    let firstSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [sharedEpisode]
      )
    )

    let secondSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode(guid: sharedGUID, mediaURL: sharedMediaURL)]
      )
    )

    #expect(secondSeries.episodes.count == 1)
    #expect(secondSeries.episodes[0].guid == sharedGUID)
    #expect(secondSeries.episodes[0].mediaURL == sharedMediaURL)
    #expect(secondSeries.podcast.id != firstSeries.podcast.id)

    try await repo.db.read { db in
      let count =
        try Episode
        .filter(Episode.Columns.guid == sharedGUID && Episode.Columns.mediaURL == sharedMediaURL)
        .fetchCount(db)
      #expect(count == 2)
    }
  }
}
