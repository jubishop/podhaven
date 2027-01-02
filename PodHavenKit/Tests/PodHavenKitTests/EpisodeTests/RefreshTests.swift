// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKitTesting
import Tagged
import Testing

@Suite("of Episode refresh tests", .container)
class EpisodeRefreshTests {
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.userSettings) private var userSettings

  @Test("that a series with new episodes can be refreshed")
  func refreshSeriesWithNewEpisodes() async throws {
    // Step 1: Insert podcast and episodes into repo
    let unsavedPodcast = try Create.unsavedPodcast(
      feedURL: FeedURL(URL.valid()),
      title: "original podcast title",
      image: URL.valid(),
      description: "original podcast description",
      link: URL.valid(),
      subscriptionDate: nil
    )
    let unsavedEpisode = try Create.unsavedEpisode(
      mediaURL: MediaURL(URL.valid()),
      title: "original episode title",
      pubDate: 100.minutesAgo,
      duration: CMTime.seconds(300),
      description: "original episode description",
      link: URL.valid(),
      image: URL.valid()
    )
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [unsavedEpisode]
      )
    )

    let originalPodcast = podcastSeries.podcast
    let originalEpisode = try #require(podcastSeries.episodes.first)

    // Step 2: Update user state and duration (simulating PodAVPlayer updating duration)
    let actualDuration = CMTime.seconds(1800)  // 30 minutes actual duration from media file
    let currentTime = CMTime.seconds(120)
    try await repo.markSubscribed(originalPodcast.id)
    try await repo.markFinished(originalEpisode.id)
    try await repo.updateCurrentTime(originalEpisode.id, currentTime: currentTime)
    try await repo.updateDuration(originalEpisode.id, duration: actualDuration)
    try await queue.unshift(originalEpisode.id)

    // Step 3: Call updateSeries with RSS feed data (simulating what would come from a feed refresh)
    let newFeedURL = FeedURL(URL.valid())
    let newPodcastTitle = "new podcast title"
    let newPodcastImage = URL.valid()
    let newPodcastDescription = "new podcast description"
    let newPodcastLink = URL.valid()
    let newLastUpdate = 10.minutesAgo

    let updatedPodcast = try Podcast(
      id: originalPodcast.id,
      creationDate: originalPodcast.creationDate,
      from: Create.unsavedPodcast(
        feedURL: newFeedURL,
        title: newPodcastTitle,
        image: newPodcastImage,
        description: newPodcastDescription,
        link: newPodcastLink,
        lastUpdate: newLastUpdate
      )
    )

    let newEpisodeGUID: GUID = GUID(String.random())
    let newEpisodeMedia = MediaURL(URL.valid())
    let newEpisodeTitle = "new episode title"
    let newEpisodePubDate = 50.minutesAgo
    let newEpisodeDuration = CMTime.seconds(600)
    let newEpisodeDescription = "new episode description"
    let newEpisodeLink = URL.valid()
    let newEpisodeImage = URL.valid()
    let newPublisherTranscriptReference = PublisherTranscriptReference(
      url: URL.valid(),
      mimeType: "text/vtt",
      language: "en"
    )

    let updatedEpisode = try Episode(
      id: originalEpisode.id,
      creationDate: originalEpisode.creationDate,
      from: Create.unsavedEpisode(
        guid: newEpisodeGUID,
        mediaURL: newEpisodeMedia,
        title: newEpisodeTitle,
        pubDate: newEpisodePubDate,
        duration: newEpisodeDuration,
        description: newEpisodeDescription,
        link: newEpisodeLink,
        image: newEpisodeImage,
        publisherTranscriptReferences: [newPublisherTranscriptReference]
      )
    )

    let newUnsavedEpisode = try Create.unsavedEpisode(title: "episode 2")
    let updatedFeedMergeEpisode = FeedMergeEpisode(
      id: updatedEpisode.id,
      from: updatedEpisode.unsaved
    )
    let automation =
      try await repo.updateSeriesFromFeed(
        podcast: updatedPodcast,
        updatedPodcast: updatedPodcast,
        unsavedEpisodes: [newUnsavedEpisode],
        existingEpisodes: [updatedFeedMergeEpisode]
      )
      .automation
    #expect(automation?.episodes.map(\.mediaGUID) == [newUnsavedEpisode.mediaGUID])
    #expect(automation?.podcast.title == newPodcastTitle)

    // Step 4: Confirm user state from step 2 wasn't overwritten by step 3
    let updatedSeries = try #require(try await repo.storedSeries(originalPodcast.id))
    let updatedExistingEpisode = try #require(
      updatedSeries.episodes.first { $0.title == newEpisodeTitle }
    )

    // Verify we're testing all Podcast RSS columns (test will fail if rssUpdatableColumns changes)
    let podcastRSSColumnNames = Set(updatedPodcast.rssUpdatableColumns.map { $0.0.name })
    let expectedPodcastColumns = Set([
      "feedURL", "title", "image", "description", "link",
    ])
    #expect(
      podcastRSSColumnNames == expectedPodcastColumns,
      "Test must be updated if Podcast.rssUpdatableColumns changes"
    )

    // All RSS attributes should be updated for podcast
    #expect(updatedSeries.podcast.feedURL == newFeedURL)
    #expect(updatedSeries.podcast.title == newPodcastTitle)
    #expect(updatedSeries.podcast.image == newPodcastImage)
    #expect(updatedSeries.podcast.description == newPodcastDescription)
    #expect(updatedSeries.podcast.link == newPodcastLink)

    // Verify we're testing all Episode RSS columns (test will fail if rssUpdatableColumns changes)
    let episodeRSSColumnNames = Set(updatedEpisode.rssUpdatableColumns.map { $0.0.name })
    let expectedEpisodeColumns = Set([
      "guid", "mediaURL", "title", "pubDate", "description", "link", "image",
      "publisherTranscriptReferencesJSON",
    ])
    #expect(
      episodeRSSColumnNames == expectedEpisodeColumns,
      "Test must be updated if Episode.rssUpdatableColumns changes"
    )
    #expect(
      Set(updatedFeedMergeEpisode.rssUpdatableColumns.map { $0.0.name })
        == expectedEpisodeColumns,
      "FeedMergeEpisode must update every Episode RSS column"
    )
    #expect(
      Set(
        FeedMergeEpisode.databaseSelection.compactMap {
          ($0 as? any ColumnExpression)?.name
        }
      ) == expectedEpisodeColumns.union(["id", "duration"]),
      "FeedMergeEpisode must select only the fields needed to merge RSS updates"
    )
    #expect(
      FeedMergeEpisode.databaseSelection.count == expectedEpisodeColumns.count + 2,
      "FeedMergeEpisode must not include extra derived selections"
    )

    // RSS attributes should be updated for existing episode (excluding duration)
    #expect(updatedExistingEpisode.guid == newEpisodeGUID)
    #expect(updatedExistingEpisode.mediaURL == newEpisodeMedia)
    #expect(updatedExistingEpisode.title == newEpisodeTitle)
    #expect(updatedExistingEpisode.pubDate.approximatelyEquals(newEpisodePubDate))
    #expect(updatedExistingEpisode.description == newEpisodeDescription)
    #expect(updatedExistingEpisode.link == newEpisodeLink)
    #expect(updatedExistingEpisode.image == newEpisodeImage)
    #expect(
      updatedExistingEpisode.publisherTranscriptReferences == [newPublisherTranscriptReference]
    )

    // Non-RSS attributes should be preserved (not overwritten by original values)
    #expect(updatedSeries.podcast.subscribed == true)
    #expect(updatedExistingEpisode.currentTime == currentTime)
    #expect(updatedExistingEpisode.finishDate != nil)
    #expect(updatedExistingEpisode.queueOrder == 0)
    #expect(updatedExistingEpisode.duration == actualDuration)
  }

  @Test("that two podcasts can persist the same guid and mediaURL")
  func crossPodcastDuplicateMediaGUID() async throws {
    let sharedGUID: GUID = GUID(String.random())
    let sharedMediaURL = MediaURL(URL.valid())

    let seriesA = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(title: "Podcast A"),
        unsavedEpisodes: [
          try Create.unsavedEpisode(
            guid: sharedGUID,
            mediaURL: sharedMediaURL,
            title: "Shared episode in A"
          )
        ]
      )
    )

    let seriesB = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(title: "Podcast B"),
        unsavedEpisodes: [try Create.unsavedEpisode(title: "B's own episode")]
      )
    )

    // Podcast B republishes an episode that already exists under Podcast A
    // with an identical guid and mediaURL, as overlapping Substack aggregate
    // and section feeds do. The per-podcast keys never collide here; only a
    // global (guid, mediaURL) key would, and it must not wipe B's whole feed.
    let duplicate = try Create.unsavedEpisode(
      guid: sharedGUID,
      mediaURL: sharedMediaURL,
      title: "Shared episode in B"
    )

    try await repo.updateSeriesFromFeed(
      podcast: seriesB.podcast,
      updatedPodcast: nil,
      unsavedEpisodes: [duplicate],
      existingEpisodes: []
    )

    let refreshedB = try await repo.storedSeries(seriesB.podcast.id)
    #expect(refreshedB?.episodes.contains { $0.mediaGUID == duplicate.mediaGUID } == true)

    let refreshedA = try await repo.storedSeries(seriesA.podcast.id)
    #expect(
      refreshedA?.episodes
        .contains {
          $0.mediaGUID == MediaGUID(guid: sharedGUID, mediaURL: sharedMediaURL)
        } == true
    )
  }

  @Test("auto-queue limit trims the queue to a podcast's N newest episodes by pubDate")
  func autoQueueLimitKeepsNewestByPubDate() async throws {
    // Auto-queue on bottom, but keep only the two newest episodes queued.
    let podcast = try await Create.podcast(
      subscriptionDate: Date(),
      queueAllEpisodes: .onBottom,
      autoQueueLimit: 2
    )

    // Three episodes arrive in one refresh. Their feed order deliberately differs
    // from pubDate order so the test proves the OLDEST by pubDate is dropped, not
    // merely whichever landed last in the queue.
    let oldest = try Create.unsavedEpisode(title: "oldest", pubDate: 300.minutesAgo)
    let newest = try Create.unsavedEpisode(title: "newest", pubDate: 100.minutesAgo)
    let middle = try Create.unsavedEpisode(title: "middle", pubDate: 200.minutesAgo)

    let newEpisodes =
      try await repo.updateSeriesFromFeed(
        podcast: podcast,
        updatedPodcast: nil,
        unsavedEpisodes: [oldest, newest, middle],
        existingEpisodes: []
      )
      .automation
    #expect(newEpisodes?.episodes.count == 3)

    let queuedTitles = try await repo.db.read { db in
      Set(try Episode.all().queued().fetchAll(db).map(\.title))
    }
    #expect(queuedTitles == ["newest", "middle"])
  }

  @Test("that updateSeriesFromFeed dates lastUpdate from the date provider")
  func updateSeriesFromFeedDatesLastUpdateFromDateProvider() async throws {
    let podcast = try await Create.podcast()
    let now = 1.hoursAgo
    Container.shared.fakeDate().freeze(at: now)

    try await repo.updateSeriesFromFeed(
      podcast: podcast,
      updatedPodcast: nil,
      unsavedEpisodes: [],
      existingEpisodes: []
    )

    let updatedPodcast = try #require(try await repo.podcast(podcast.id))
    #expect(updatedPodcast.lastUpdate.approximatelyEquals(now, accuracy: .seconds(1)))
  }

  @Test(
    "auto-queue on bottom without autoQueueLimit appends the default limit's newest, oldest first"
  )
  func autoQueueOnBottomWithoutLimitAppendsDefaultLimitOldestFirst() async throws {
    let podcast = try await Create.podcast(
      subscriptionDate: Date(),
      queueAllEpisodes: .onBottom,
      autoQueueLimit: nil
    )
    let limit = PodcastSettings.defaultAutoQueueLimit
    let newestFirstTitles = (0..<(limit + 2)).map { "episode \($0)" }

    _ = try await repo.updateSeriesFromFeed(
      podcast: podcast,
      updatedPodcast: nil,
      unsavedEpisodes: try newestFirstTitles.enumerated()
        .map { index, title in
          try Create.unsavedEpisode(title: title, pubDate: (index + 1).hoursAgo)
        },
      existingEpisodes: []
    )

    let queuedTitles = try await repo.db.read { db in
      try Episode.all().queued().order(\.queueOrder.asc).fetchAll(db).map(\.title)
    }
    #expect(queuedTitles == Array(newestFirstTitles.prefix(limit).reversed()))
  }

  @Test(
    "auto-queue on top without autoQueueLimit unshifts the default limit's newest, newest first"
  )
  func autoQueueOnTopWithoutLimitUnshiftsDefaultLimitNewestFirst() async throws {
    let other = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode(title: "other")]
      )
    )
    try await queue.append(other.episodes.map(\.id))
    let podcast = try await Create.podcast(
      subscriptionDate: Date(),
      queueAllEpisodes: .onTop,
      autoQueueLimit: nil
    )
    let limit = PodcastSettings.defaultAutoQueueLimit
    let newestFirstTitles = (0..<(limit + 2)).map { "episode \($0)" }

    _ = try await repo.updateSeriesFromFeed(
      podcast: podcast,
      updatedPodcast: nil,
      unsavedEpisodes: try newestFirstTitles.enumerated().reversed()
        .map { index, title in
          try Create.unsavedEpisode(title: title, pubDate: (index + 1).hoursAgo)
        },
      existingEpisodes: []
    )

    let queuedTitles = try await repo.db.read { db in
      try Episode.all().queued().order(\.queueOrder.asc).fetchAll(db).map(\.title)
    }
    #expect(queuedTitles == Array(newestFirstTitles.prefix(limit)) + ["other"])
  }

  @Test("auto-queue limit is not enforced on a refresh that queues no new episodes")
  func autoQueueLimitSkippedWhenNoNewEpisodes() async throws {
    // Auto-queue on bottom with a limit of 1, but the user has manually queued
    // two of the podcast's episodes — already above the limit.
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(
          subscriptionDate: Date(),
          queueAllEpisodes: .onBottom,
          autoQueueLimit: 1
        ),
        unsavedEpisodes: [
          try Create.unsavedEpisode(title: "older", pubDate: 200.minutesAgo),
          try Create.unsavedEpisode(title: "newer", pubDate: 100.minutesAgo),
        ]
      )
    )
    try await queue.append(podcastSeries.episodes.map(\.id))

    // A refresh arrives that queues nothing (e.g. only a metadata change).
    let newEpisodes =
      try await repo.updateSeriesFromFeed(
        podcast: podcastSeries.podcast,
        updatedPodcast: nil,
        unsavedEpisodes: [],
        existingEpisodes: []
      )
      .automation
    #expect(newEpisodes == nil)

    // Both manually-queued episodes survive: the limit only trims when an
    // episode is actually auto-queued, not on every feed change.
    let queuedTitles = try await repo.db.read { db in
      Set(try Episode.all().queued().fetchAll(db).map(\.title))
    }
    #expect(queuedTitles == ["older", "newer"])
  }

  @Test(
    "auto-queue limit evicts the podcast's oldest to admit a newer episode when the queue is full"
  )
  func autoQueueLimitSwapsOldestWhenQueueFull() async throws {
    // Global queue holds only two episodes; the podcast keeps its two newest.
    userSettings.$maxQueueLength.new(2)

    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(
          subscriptionDate: Date(),
          queueAllEpisodes: .onBottom,
          autoQueueLimit: 2
        ),
        unsavedEpisodes: [
          try Create.unsavedEpisode(title: "oldest", pubDate: 300.minutesAgo),
          try Create.unsavedEpisode(title: "middle", pubDate: 200.minutesAgo),
        ]
      )
    )
    // Fill the queue to its max with the podcast's two existing episodes.
    try await queue.append(podcastSeries.episodes.map(\.id))

    // A refresh brings a newer episode while the queue is already full.
    let newEpisodes =
      try await repo.updateSeriesFromFeed(
        podcast: podcastSeries.podcast,
        updatedPodcast: nil,
        unsavedEpisodes: [try Create.unsavedEpisode(title: "newest", pubDate: 100.minutesAgo)],
        existingEpisodes: []
      )
      .automation
    #expect(newEpisodes?.episodes.count == 1)

    // The oldest is evicted to make room; the two newest remain queued.
    let queuedTitles = try await repo.db.read { db in
      Set(try Episode.all().queued().fetchAll(db).map(\.title))
    }
    #expect(queuedTitles == ["middle", "newest"])
  }

  @Test("auto-queue limit on top evicts the podcast's own oldest, not another podcast's, when full")
  func autoQueueLimitOnTopEvictsOwnOldestWhenQueueFull() async throws {
    userSettings.$maxQueueLength.new(3)

    // An unrelated podcast with one queued episode that must be left alone.
    let other = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode(title: "other", pubDate: 500.minutesAgo)]
      )
    )
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(
          subscriptionDate: Date(),
          queueAllEpisodes: .onTop,
          autoQueueLimit: 2
        ),
        unsavedEpisodes: [
          try Create.unsavedEpisode(title: "oldest", pubDate: 300.minutesAgo),
          try Create.unsavedEpisode(title: "middle", pubDate: 200.minutesAgo),
        ]
      )
    )
    // Fill the queue to its max of three: the other podcast plus this one's two.
    try await queue.append(other.episodes.map(\.id))
    try await queue.append(podcastSeries.episodes.map(\.id))

    // A refresh brings a newer episode for the limited podcast while full.
    _ = try await repo.updateSeriesFromFeed(
      podcast: podcastSeries.podcast,
      updatedPodcast: nil,
      unsavedEpisodes: [try Create.unsavedEpisode(title: "newest", pubDate: 100.minutesAgo)],
      existingEpisodes: []
    )

    // The unrelated podcast keeps its episode; the limited podcast keeps its two
    // newest, with the freshly auto-queued episode placed on top of the queue.
    let queuedTitles = try await repo.db.read { db in
      try Episode.all().queued().order(\.queueOrder.asc).fetchAll(db).map(\.title)
    }
    #expect(queuedTitles == ["newest", "other", "middle"])
  }

  @Test("auto-queue limit does not evict when a refresh brings only episodes older than the limit")
  func autoQueueLimitDoesNotEvictWhenNoIncomingSurvives() async throws {
    // The podcast is already over its limit: three episodes queued, limit 2.
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(
          subscriptionDate: Date(),
          queueAllEpisodes: .onBottom,
          autoQueueLimit: 2
        ),
        unsavedEpisodes: [
          try Create.unsavedEpisode(title: "newest", pubDate: 100.minutesAgo),
          try Create.unsavedEpisode(title: "middle", pubDate: 200.minutesAgo),
          try Create.unsavedEpisode(title: "oldest", pubDate: 300.minutesAgo),
        ]
      )
    )
    try await queue.append(podcastSeries.episodes.map(\.id))

    // A refresh brings a brand-new episode older than everything stored, so it
    // is back catalog and is never auto-queued.
    let newEpisodes =
      try await repo.updateSeriesFromFeed(
        podcast: podcastSeries.podcast,
        updatedPodcast: nil,
        unsavedEpisodes: [try Create.unsavedEpisode(title: "ancient", pubDate: 400.minutesAgo)],
        existingEpisodes: []
      )
      .automation
    #expect(newEpisodes == nil)

    // Nothing was auto-queued, so nothing is evicted — all three remain queued.
    let queuedTitles = try await repo.db.read { db in
      Set(try Episode.all().queued().fetchAll(db).map(\.title))
    }
    #expect(queuedTitles == ["newest", "middle", "oldest"])
  }
}
