// Copyright Justin Bishop, 2025

import CoreMedia
import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import Logging
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Semaphore
import Tagged
import Testing

@testable import PodHaven

@Suite("of Episode deletion and cache tests", .container, .timeLimit(.minutes(5)))
class EpisodeDeletionAndCacheTests {
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.fakeDownloadedAudioLoader) private var audioLoader
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.repo) private var repo

  private var fileManager: FakeFileManager {
    Container.shared.fakeFileManager()
  }
  private var session: FakeDataFetchable {
    Container.shared.fakeCacheManagerSession()
  }

  // MARK: - Deletion Tests

  @Test("that batch podcast deletion removes every cached episode file")
  func batchPodcastDeletionRemovesCachedFiles() async throws {
    let firstSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [
          try Create.unsavedEpisode(cachedFilename: "episode-1.mp3"),
          try Create.unsavedEpisode(),
        ]
      )
    )
    let secondSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [
          try Create.unsavedEpisode(cachedFilename: "episode-2.mp3"),
          try Create.unsavedEpisode(cachedFilename: "episode-3.mp3"),
        ]
      )
    )
    let podcastIDs = [firstSeries.podcast.id, secondSeries.podcast.id]
    let episodes = Array(
      (firstSeries.episodes + secondSeries.episodes)
        .filter { $0.cacheStatus == .cached }
    )

    for episode in episodes {
      guard let cachedURL = episode.cachedURL else {
        Assert.fatal("Episode should have cached URL")
      }
      try await fileManager.writeData(Data(UUID().uuidString.utf8), to: cachedURL.rawValue)
      try await CacheHelpers.waitForCachedFile(cachedURL)
    }

    let count = try await Container.shared.podcastDeleter().delete(podcastIDs)
    #expect(count == 2)
    for podcastID in podcastIDs {
      #expect(try await repo.podcast(podcastID) == nil)
    }

    for episode in episodes {
      guard let cachedURL = episode.cachedURL
      else { Assert.fatal("Episode should have cached URL") }
      try await CacheHelpers.waitForCachedFileRemoved(cachedURL)
    }
  }

  @Test("that deleting one podcast preserves cache shared by a surviving episode")
  func deletionPreservesCacheSharedBySurvivingEpisode() async throws {
    let mediaURL = MediaURL(
      try #require(URL(string: "https://example.com/shared-episode.mp3"))
    )
    let cachedFilename = "shared-episode.mp3"
    let firstSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [
          try Create.unsavedEpisode(
            mediaURL: mediaURL,
            cachedFilename: cachedFilename
          )
        ]
      )
    )
    let survivingSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [
          try Create.unsavedEpisode(
            mediaURL: mediaURL,
            cachedFilename: cachedFilename
          )
        ]
      )
    )
    let deletedEpisode = try #require(firstSeries.episodes.first)
    let survivingEpisode = try #require(survivingSeries.episodes.first)
    let cachedURL = try #require(deletedEpisode.cachedURL)
    #expect(survivingEpisode.cachedURL == cachedURL)
    let cachedData = Data("shared cache".utf8)
    try await fileManager.writeData(cachedData, to: cachedURL.rawValue)

    #expect(try await Container.shared.podcastDeleter().delete(firstSeries.podcast.id))

    #expect(try await repo.episode(deletedEpisode.id) == nil)
    #expect(try await repo.episode(survivingEpisode.id)?.cachedURL == cachedURL)
    #expect(try await fileManager.readData(from: cachedURL.rawValue) == cachedData)
  }

  @Test("that failed podcast deletion preserves cached files and metadata")
  func failedPodcastDeletionPreservesCache() async throws {
    let cachedData = Data("retained cache".utf8)
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [
          try Create.unsavedEpisode(cachedFilename: "retained-after-failure.mp3")
        ]
      )
    )
    let episode = try #require(series.episodes.first)
    let cachedURL = try #require(episode.cachedURL)
    try await fileManager.writeData(cachedData, to: cachedURL.rawValue)
    try await Container.shared.appDB().unsafeTestDB
      .write { db in
        try db.execute(
          sql: """
            CREATE TEMP TRIGGER fail_podcast_delete
            BEFORE DELETE ON podcast
            BEGIN
              SELECT RAISE(ABORT, 'simulated podcast deletion failure');
            END
            """
        )
      }

    await #expect(throws: DatabaseError.self) {
      try await Container.shared.podcastDeleter().delete(series.podcast.id)
    }

    let retainedEpisode = try await repo.episode(episode.id)
    #expect(retainedEpisode?.cachedURL == cachedURL)
    #expect(try await fileManager.readData(from: cachedURL.rawValue) == cachedData)
  }

  @Test("that deletion cleans an episode committed before its database transaction")
  func deletionCleansEpisodeCommittedAtTransactionBoundary() async throws {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(unsavedPodcast: try Create.unsavedPodcast())
    )
    let cachedFilename = "concurrent-refresh.mp3"
    let cachedURL = CachedURL(filename: cachedFilename)
    try await fileManager.writeData(Data("concurrent cache".utf8), to: cachedURL.rawValue)

    var unsavedEpisode = try Create.unsavedEpisode(cachedFilename: cachedFilename)
    unsavedEpisode.podcastId = series.podcast.id
    let episodeToInsert = unsavedEpisode
    let insertedEpisodeID = ThreadSafe<Episode.ID?>(nil)
    let insertionFailure = ThreadSafe<String?>(nil)
    Container.shared.fakeContinuousClock()
      .runBeforeNextNow {
        do {
          try Container.shared.appDB().unsafeTestDB
            .write { db in
              let episode = episodeToInsert
              let inserted = try episode.insertAndFetch(db, as: Episode.self)
              insertedEpisodeID(inserted.id)
            }
        } catch {
          insertionFailure(ErrorKit.message(for: error))
        }
      }

    #expect(try await Container.shared.podcastDeleter().delete(series.podcast.id))
    try #require(insertionFailure() == nil)
    let episodeID = try #require(insertedEpisodeID())
    #expect(try await repo.episode(episodeID) == nil)
    #expect(!fileManager.fileExists(at: cachedURL.rawValue))
  }

  @Test("that one cache removal failure does not stop podcast deletion or later cleanup")
  func cacheRemovalFailureDoesNotStopDeletion() async throws {
    try await LogCapture.withSink { sink in
      let series = try await repo.insertSeries(
        UnsavedPodcastSeries(
          unsavedPodcast: try Create.unsavedPodcast(),
          unsavedEpisodes: [
            try Create.unsavedEpisode(cachedFilename: "failing-removal.mp3"),
            try Create.unsavedEpisode(cachedFilename: "successful-removal.mp3"),
          ]
        )
      )
      let failingEpisode = series.episodes[0]
      let successfulEpisode = series.episodes[1]
      let failingURL = try #require(failingEpisode.cachedURL)
      let successfulURL = try #require(successfulEpisode.cachedURL)
      try await fileManager.writeData(Data("retained".utf8), to: failingURL.rawValue)
      try await fileManager.writeData(Data("removed".utf8), to: successfulURL.rawValue)
      fileManager.setRemoveItemError(TestError.simulatedFailure, for: failingURL.rawValue)

      #expect(try await Container.shared.podcastDeleter().delete(series.podcast.id))

      #expect(try await repo.podcast(series.podcast.id) == nil)
      #expect(fileManager.fileExists(at: failingURL.rawValue))
      #expect(!fileManager.fileExists(at: successfulURL.rawValue))
      let cleanupErrors = sink.captured()
        .filter {
          $0.label == "Database/podcastDeleter"
            && $0.level == .error
            && $0.message.contains(failingURL.rawValue.lastPathComponent)
            && $0.message.contains(String(describing: failingEpisode.id))
        }
      #expect(cleanupErrors.count == 1)
    }
  }

  @Test("that successful deletion cancels only target downloads and resolves every waiter")
  func successfulDeletionCancelsTargetDownloadsAndResolvesWaiters() async throws {
    let targetSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )
    let targetEpisode = try #require(targetSeries.episodes.first)
    let unrelatedEpisode = try await Create.podcastEpisode()
    let fakeRepo = try #require(repo as? FakeRepo)
    let cacheManager = self.cacheManager

    fakeRepo.episodeFetchHold.holdNext()
    let firstWaiter = Task {
      try await cacheManager.cachedURL(downloadingIfNeeded: targetEpisode.id)
    }
    let targetTaskID = try await CacheHelpers.waitForDownloadTask(targetEpisode.id)
    try await CacheHelpers.waitForResumed(targetTaskID)
    try await fakeRepo.episodeFetchHold.waitForParked()

    fakeRepo.episodeFetchHold.holdNext()
    let secondWaiter = Task {
      try await cacheManager.cachedURL(downloadingIfNeeded: targetEpisode.id)
    }
    try await fakeRepo.episodeFetchHold.waitForParked(count: 2)

    let unrelatedTaskID = try await CacheHelpers.downloadToCache(unrelatedEpisode.id)

    #expect(try await Container.shared.podcastDeleter().delete(targetSeries.podcast.id))

    let targetCancelled =
      session.downloadTasks()[id: targetTaskID]?.isCancelled() == true
    let unrelatedCancelled =
      session.downloadTasks()[id: unrelatedTaskID]?.isCancelled() == true
    #expect(targetCancelled)
    #expect(!unrelatedCancelled)

    fakeRepo.episodeFetchHold.release()
    if !targetCancelled {
      try await CacheHelpers.simulateBackgroundFailure(targetTaskID)
    }
    #expect(try await firstWaiter.valueUnlessCancelled() == nil)
    #expect(try await secondWaiter.valueUnlessCancelled() == nil)
    if targetCancelled {
      try await CacheHelpers.simulateBackgroundFailure(
        targetTaskID,
        error: URLError(.cancelled)
      )
    }

    let unrelatedData = Data.random()
    try await CacheHelpers.simulateBackgroundFinish(unrelatedTaskID, data: unrelatedData)
    let unrelatedURL = try #require(
      try await cacheManager.cachedURL(downloadingIfNeeded: unrelatedEpisode.id)
    )
    #expect(try await CacheHelpers.cachedFileData(for: unrelatedURL) == unrelatedData)
  }

  @Test("that deletion invalidates a target download before its task is published")
  func deletionInvalidatesDownloadBeforeTaskPublication() async throws {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )
    let episode = try #require(series.episodes.first)
    let fakeRepo = try #require(repo as? FakeRepo)
    fakeRepo.downloadClaimHold.holdNext()
    let cacheManager = self.cacheManager
    let pendingDownload = Task {
      try await cacheManager.downloadToCache(for: episode.id)
    }
    defer { pendingDownload.cancel() }
    try await fakeRepo.downloadClaimHold.waitForParked()

    #expect(try await Container.shared.podcastDeleter().delete(series.podcast.id))
    fakeRepo.downloadClaimHold.release()
    #expect(try await pendingDownload.valueUnlessCancelled() == nil)

    let description = String(episode.id.rawValue)
    let task = try #require(
      session.downloadTasks().first { $0.taskDescription == description }
    )
    let wasCancelled = task.isCancelled()
    let wasResumed = task.isResumed()
    #expect(wasCancelled)
    #expect(!wasResumed)
  }

  @Test("that failed deletion leaves an active download usable")
  func failedDeletionLeavesActiveDownloadUsable() async throws {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )
    let episode = try #require(series.episodes.first)
    let cacheManager = self.cacheManager
    let waiter = Task {
      try await cacheManager.cachedURL(downloadingIfNeeded: episode.id)
    }
    let taskID = try await CacheHelpers.waitForDownloadTask(episode.id)
    try await CacheHelpers.waitForResumed(taskID)
    try await Container.shared.appDB().unsafeTestDB
      .write { db in
        try db.execute(
          sql: """
            CREATE TEMP TRIGGER fail_active_download_podcast_delete
            BEFORE DELETE ON podcast
            BEGIN
              SELECT RAISE(ABORT, 'simulated podcast deletion failure');
            END
            """
        )
      }

    await #expect(throws: DatabaseError.self) {
      try await Container.shared.podcastDeleter().delete(series.podcast.id)
    }

    #expect(session.downloadTasks()[id: taskID]?.isCancelled() == false)
    let data = Data.random()
    try await CacheHelpers.simulateBackgroundFinish(taskID, data: data)
    let cachedURL = try #require(try await waiter.valueUnlessCancelled())
    #expect(try await CacheHelpers.cachedFileData(for: cachedURL) == data)
    #expect(try await repo.episode(episode.id)?.cachedURL == cachedURL)
  }

  @Test("that deleting a podcast with a playing episode stops playback")
  func deletePodcastWithPlayingEpisode() async throws {
    let unsavedPodcast = try Create.unsavedPodcast()
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [Create.unsavedEpisode()]
      )
    )

    // Load and play episode
    let podcast = series.podcast
    let podcastEpisode = PodcastEpisode(
      podcast: podcast,
      episode: try #require(series.episodes.first)
    )
    let onDeck = try await PlayHelpers.load(podcastEpisode)
    #expect(onDeck.id == podcastEpisode.id)

    // Delete podcast
    try await Container.shared.podcastDeleter().delete(podcast.id)
    try await PlayHelpers.waitFor(.stopped)
    try await PlayHelpers.waitForOnDeck(nil)
  }

  @Test("that deletion succeeds when cached file is missing")
  func deletePodcastSucceedsWhenCachedFileMissing() async throws {
    try await LogCapture.withSink { sink in
      let unsavedPodcast = try Create.unsavedPodcast()
      let episode = try Create.unsavedEpisode(cachedFilename: "missing.mp3")
      let series = try await repo.insertSeries(
        UnsavedPodcastSeries(
          unsavedPodcast: unsavedPodcast,
          unsavedEpisodes: [episode]
        )
      )
      let podcast = series.podcast
      let cachedURL = try #require(series.episodes.first?.cachedURL)

      // No file written to the cached location

      // Delete podcast - should succeed even though cached file doesn't exist
      let deletionSucceeded = try await Container.shared.podcastDeleter().delete(podcast.id)
      #expect(deletionSucceeded == true)

      let afterDeletion = try await repo.storedSeries(podcast.id)
      #expect(afterDeletion == nil)
      let cleanupLogs = sink.captured()
        .filter {
          $0.label == "Database/podcastDeleter"
            && $0.message.contains(cachedURL.rawValue.lastPathComponent)
        }
      #expect(cleanupLogs.count == 1)
      #expect(cleanupLogs.first?.level == .debug)
    }
  }

  @Test("download finishing for a deleted episode is cleaned up")
  func downloadFinishingForADeletedEpisodeIsCleanedUp() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.downloadToCache(podcastEpisode.id)

    try await Container.shared.podcastDeleter().delete(podcastEpisode.podcast.id)

    let fileURL = try await CacheHelpers.simulateBackgroundFinish(taskID)
    try await CacheHelpers.waitForFileRemoved(fileURL)
  }

  @Test("deletion invalidates a gated finalization while its file is staged")
  func deletionInvalidatesGatedDownloadFinalization() async throws {
    cacheManager.start()
    let assetLoadStarted = AsyncSemaphore(value: 0)
    let finishAssetLoad = AsyncSemaphore(value: 0)
    let stagedFileURL = ThreadSafe<URL?>(nil)
    await audioLoader.setHandler { url in
      stagedFileURL(url)
      assetLoadStarted.signal()
      await finishAssetLoad.wait()
      return (true, CMTime.seconds(30))
    }
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.downloadToCache(podcastEpisode.id)

    let finish = Task { try await CacheHelpers.simulateBackgroundFinish(taskID) }
    defer {
      finish.cancel()
      finishAssetLoad.signal()
    }
    try await assetLoadStarted.waitUnlessCancelled()
    let stagedURL = try #require(stagedFileURL())
    #expect(fileManager.fileExists(at: stagedURL))
    #expect(
      try fileManager
        .contentsOfDirectory(
          at: CachedURL.directory,
          includingPropertiesForKeys: nil,
          options: []
        )
        .isEmpty
    )

    #expect(try await Container.shared.podcastDeleter().delete(podcastEpisode.podcast.id))
    finishAssetLoad.signal()
    let temporaryURL = try await finish.valueUnlessCancelled()

    #expect(
      try fileManager.contentsOfDirectory(
        at: CachedURL.directory,
        includingPropertiesForKeys: nil,
        options: []
      )
      .isEmpty
    )
    #expect(!fileManager.fileExists(at: stagedURL))
    #expect(!fileManager.fileExists(at: temporaryURL))
  }

  @Test("deletion invalidation preserves a destination referenced by a surviving episode")
  func deletionInvalidationPreservesSharedDestination() async throws {
    let sharedMediaURL = MediaURL(
      try #require(URL(string: "https://example.com/shared-finalization.mp3"))
    )
    let survivingSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode(mediaURL: sharedMediaURL)]
      )
    )
    let survivingEpisode = try #require(survivingSeries.episodes.first)
    let survivingTaskID = try await CacheHelpers.downloadToCache(survivingEpisode.id)
    let originalData = Data("original shared finalization".utf8)
    try await CacheHelpers.simulateBackgroundFinish(survivingTaskID, data: originalData)
    let sharedCachedURL = try await CacheHelpers.waitForCached(survivingEpisode.id)

    let targetSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode(mediaURL: sharedMediaURL)]
      )
    )
    let targetEpisode = try #require(targetSeries.episodes.first)
    let targetTaskID = try await CacheHelpers.downloadToCache(targetEpisode.id)
    let assetLoadStarted = AsyncSemaphore(value: 0)
    let finishAssetLoad = AsyncSemaphore(value: 0)
    await audioLoader.setHandler { _ in
      assetLoadStarted.signal()
      await finishAssetLoad.wait()
      return (true, CMTime.seconds(30))
    }
    let replacementData = Data.random()
    let finish = Task {
      try await CacheHelpers.simulateBackgroundFinish(targetTaskID, data: replacementData)
    }
    defer {
      finish.cancel()
      finishAssetLoad.signal()
    }
    try await assetLoadStarted.waitUnlessCancelled()
    #expect(fileManager.fileExists(at: sharedCachedURL.rawValue))

    #expect(try await Container.shared.podcastDeleter().delete(targetSeries.podcast.id))
    finishAssetLoad.signal()
    let temporaryURL = try await finish.valueUnlessCancelled()

    #expect(try await repo.episode(targetEpisode.id) == nil)
    #expect(try await repo.episode(survivingEpisode.id)?.cachedURL == sharedCachedURL)
    let sharedFileExists = fileManager.fileExists(at: sharedCachedURL.rawValue)
    #expect(sharedFileExists)
    if sharedFileExists {
      #expect(try await CacheHelpers.cachedFileData(for: sharedCachedURL) == originalData)
    }
    #expect(!fileManager.fileExists(at: temporaryURL))
  }

  @Test("deletion cancellation logs the expected missing episode at debug")
  func deletionCancellationLogsAtDebug() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.downloadToCache(podcastEpisode.id)

    let captured = try await LogCapture.withSink { sink in
      #expect(try await Container.shared.podcastDeleter().delete(podcastEpisode.podcast.id))
      try await CacheHelpers.simulateBackgroundFailure(
        taskID,
        error: URLError(.cancelled)
      )
      return sink.captured()
    }

    let missingEpisodeLogs = captured.filter {
      $0.label == "Cache/backgroundDelegate"
        && $0.message.contains("No episode for task")
        && $0.message.contains(String(podcastEpisode.id.rawValue))
    }
    #expect(missingEpisodeLogs.count == 1)
    #expect(missingEpisodeLogs.first?.level == .debug)
  }

  // MARK: - Cache Tests

  @Test("cachedEpisodes returns only episodes with cached files")
  func cachedEpisodesReturnsOnlyCachedEpisodes() async throws {
    let unsavedPodcast = try Create.unsavedPodcast()

    // Create episodes with cached files
    let cachedEpisode1 = try Create.unsavedEpisode(
      title: "Cached Episode 1",
      cachedFilename: "episode-1.mp3"
    )
    let cachedEpisode2 = try Create.unsavedEpisode(
      title: "Cached Episode 2",
      cachedFilename: "episode-2.mp3"
    )

    // Create episodes without cached files
    let uncachedEpisode1 = try Create.unsavedEpisode(title: "Uncached Episode 1")
    let uncachedEpisode2 = try Create.unsavedEpisode(title: "Uncached Episode 2")

    _ = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [cachedEpisode1, uncachedEpisode1, cachedEpisode2, uncachedEpisode2]
      )
    )

    // Fetch cached episodes
    let cachedEpisodes = try await repo.cachedEpisodes()

    // Verify only cached episodes are returned
    #expect(cachedEpisodes.count == 2)
    let cachedTitles = Set(cachedEpisodes.map(\.title))
    #expect(cachedTitles == Set(["Cached Episode 1", "Cached Episode 2"]))

    // Verify all returned episodes have cached files
    #expect(cachedEpisodes.allSatisfy { $0.cachedURL != nil })
  }

  @Test("cachedEpisodes includes queued cached episodes")
  func cachedEpisodesIncludesQueuedEpisodes() async throws {
    let unsavedPodcast = try Create.unsavedPodcast()

    // Create cached episodes
    let cachedEpisode1 = try Create.unsavedEpisode(
      title: "Cached Unqueued",
      cachedFilename: "episode-1.mp3"
    )
    let cachedEpisode2 = try Create.unsavedEpisode(
      title: "Cached Queued",
      cachedFilename: "episode-2.mp3"
    )

    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [cachedEpisode1, cachedEpisode2]
      )
    )

    // Queue one of the cached episodes
    try await queue.unshift(podcastSeries.episodes[1].id)

    // Fetch cached episodes
    let cachedEpisodes = try await repo.cachedEpisodes()

    // Verify both cached episodes are returned (queued and unqueued)
    #expect(cachedEpisodes.count == 2)
    let cachedTitles = Set(cachedEpisodes.map(\.title))
    #expect(cachedTitles == Set(["Cached Unqueued", "Cached Queued"]))
  }

  @Test("cachedEpisodes returns empty array when no episodes are cached")
  func cachedEpisodesReturnsEmptyWhenNoCachedEpisodes() async throws {
    let unsavedPodcast = try Create.unsavedPodcast()
    let uncachedEpisode1 = try Create.unsavedEpisode()
    let uncachedEpisode2 = try Create.unsavedEpisode()

    try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: unsavedPodcast,
        unsavedEpisodes: [uncachedEpisode1, uncachedEpisode2]
      )
    )

    let cachedEpisodes = try await repo.cachedEpisodes()

    #expect(cachedEpisodes.isEmpty)
  }
}
