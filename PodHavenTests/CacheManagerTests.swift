// Copyright Justin Bishop, 2025

import AVFoundation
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

@Suite("of CacheManager tests", .container, .timeLimit(.minutes(5)))
@MainActor class CacheManagerTests {
  @DynamicInjected(\.cacheBackgroundDelegate) private var cacheBackgroundDelegate
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.fakeEpisodeAssetLoader) private var episodeAssetLoader
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.stateManager) private var stateManager
  @DynamicInjected(\.transcriptionQueue) private var transcriptionQueue
  @DynamicInjected(\.uiApplication) private var uiApplication

  private var fileManager: FakeFileManager {
    Container.shared.fakeFileManager()
  }
  private var session: FakeDataFetchable {
    Container.shared.fakeCacheManagerSession()
  }
  private var sharedState: SharedState {
    Container.shared.sharedState()
  }

  init() async throws {
    stateManager.start()
    cacheManager.start()
  }

  // MARK: - Queue Observation Tests

  @Test("episode added to queue gets cached")
  func episodeAddedToQueueGetsCached() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.unshiftToQueue(podcastEpisode.id)

    let data = Data.random()
    let fileURL = try await CacheHelpers.simulateBackgroundFinish(taskID, data: data)
    try await CacheHelpers.waitForNotDownloading(podcastEpisode.id)
    try await CacheHelpers.waitForFileRemoved(fileURL)

    let cachedURL = try await CacheHelpers.waitForCached(podcastEpisode.id)
    try await CacheHelpers.waitForCachedFile(cachedURL)

    let actualData = try await CacheHelpers.cachedFileData(for: cachedURL)
    #expect(actualData == data)
  }

  @Test("cached episodes live in the file manager's application support directory")
  func cachedEpisodesLiveInFileManagerApplicationSupport() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.unshiftToQueue(podcastEpisode.id)
    try await CacheHelpers.simulateBackgroundFinish(taskID)

    let cachedURL = try await CacheHelpers.waitForCached(podcastEpisode.id)
    let applicationSupport = try #require(
      fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    )
    #expect(cachedURL.rawValue.path.hasPrefix(applicationSupport.path + "/"))
  }

  @Test("second episode added to queue gets cached")
  func secondEpisodeAddedToQueueGetsCached() async throws {
    let (podcastEpisode1, podcastEpisode2) = try await Create.twoPodcastEpisodes()

    let initialTaskID = try await CacheHelpers.unshiftToQueue(podcastEpisode1.id)
    try await CacheHelpers.simulateBackgroundFinish(initialTaskID)

    let taskID = try await CacheHelpers.unshiftToQueue(podcastEpisode2.id)

    let data = Data.random()
    let fileURL = try await CacheHelpers.simulateBackgroundFinish(taskID, data: data)
    try await CacheHelpers.waitForFileRemoved(fileURL)

    let cachedURL = try await CacheHelpers.waitForCached(podcastEpisode2.id)
    try await CacheHelpers.waitForCachedFile(cachedURL)

    let actualData = try await CacheHelpers.cachedFileData(for: cachedURL)
    #expect(actualData == data)
  }

  @Test("download failure clears cache for episode")
  func downloadFailureClearsCacheForEpisode() async throws {

    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.unshiftToQueue(podcastEpisode.id)

    try await CacheHelpers.simulateBackgroundFailure(taskID)

    try await CacheHelpers.waitForNotDownloading(podcastEpisode.id)
    try await CacheHelpers.waitForNotCached(podcastEpisode.id)
  }

  @Test("multiple concurrent queued episodes are cached successfully")
  func multipleConcurrentQueuedEpisodesAreCachedSuccessfully() async throws {
    let (podcastEpisode1, podcastEpisode2) = try await Create.twoPodcastEpisodes()

    let taskID1 = try await CacheHelpers.unshiftToQueue(podcastEpisode1.id)
    let taskID2 = try await CacheHelpers.unshiftToQueue(podcastEpisode2.id)

    let data1 = Data.random()
    let fileURL1 = try await CacheHelpers.simulateBackgroundFinish(taskID1, data: data1)
    try await CacheHelpers.waitForFileRemoved(fileURL1)

    let data2 = Data.random()
    let fileURL2 = try await CacheHelpers.simulateBackgroundFinish(taskID2, data: data2)
    try await CacheHelpers.waitForFileRemoved(fileURL2)

    let cachedURL1 = try await CacheHelpers.waitForCached(podcastEpisode1.id)
    let cachedURL2 = try await CacheHelpers.waitForCached(podcastEpisode2.id)

    let actualData1 = try await CacheHelpers.cachedFileData(for: cachedURL1)
    let actualData2 = try await CacheHelpers.cachedFileData(for: cachedURL2)

    #expect(actualData1 == data1)
    #expect(actualData2 == data2)
  }

  @Test("caching updates duration from asset loader")
  func cachingUpdatesDurationFromAssetLoader() async throws {
    let expectedDuration = CMTime(seconds: 123, preferredTimescale: 1)
    await episodeAssetLoader.setDefaultHandler { _ in (true, expectedDuration) }

    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.unshiftToQueue(podcastEpisode.id)

    let fileURL = try await CacheHelpers.simulateBackgroundFinish(taskID)
    try await CacheHelpers.waitForFileRemoved(fileURL)

    let cachedURL = try await CacheHelpers.waitForCached(podcastEpisode.id)
    try await CacheHelpers.waitForCachedFile(cachedURL)

    let updatedEpisode: Episode = try #require(try await repo.episode(podcastEpisode.id))
    #expect(updatedEpisode.duration == expectedDuration)

    await episodeAssetLoader.setDefaultHandler { _ in
      (true, CMTime.seconds(Double.random(in: 1...999)))
    }
  }

  @Test("asset loader failure skips caching")
  func assetLoaderFailureSkipsCaching() async throws {
    enum LoaderFailure: Error { case failure }
    await episodeAssetLoader.setDefaultHandler { _ in throw LoaderFailure.failure }

    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.unshiftToQueue(podcastEpisode.id)

    _ = try await CacheHelpers.simulateBackgroundFinish(taskID)
    try await CacheHelpers.waitForNotCached(podcastEpisode.id)

    let episode: Episode = try #require(try await repo.episode(podcastEpisode.id))
    #expect(episode.cacheStatus == .uncached)
    #expect(episode.cachedURL == nil)
    #expect(episode.duration == .zero)
  }

  // MARK: - Delegate

  @Test("completion callback moves file immediately")
  func completionCallbackMovesFileImmediately() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.unshiftToQueue(podcastEpisode.id)

    let fileURL = try await CacheHelpers.simulateBackgroundFinish(taskID)
    #expect(!fileManager.fileExists(at: fileURL))
  }

  @Test("background completion waits for protected finalization")
  func backgroundCompletionWaitsForProtectedFinalization() async throws {
    let assetStarted = AsyncSemaphore(value: 0)
    let assetRelease = AsyncSemaphore(value: 0)
    await episodeAssetLoader.setDefaultHandler { _ in
      assetStarted.signal()
      try await assetRelease.waitUnlessCancelled()
      return (true, CMTime.seconds(30))
    }

    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.downloadToCache(podcastEpisode.id)
    let downloadTasks = session.downloadTasks()
    let task = try #require(downloadTasks[id: taskID])
    let tempFile = TestFiles.uniqueURL()
    try await fileManager.writeData(Data.random(), to: tempFile)

    let identifier = AppInfo.bundleIdentifier + ".cache.bg.test.\(UUID())"
    let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
    let backgroundSession = URLSession(configuration: configuration)
    defer { backgroundSession.invalidateAndCancel() }

    let completionCalled = ThreadSafe(false)
    cacheBackgroundDelegate.store(id: URLSessionConfiguration.ID(identifier)) {
      completionCalled(true)
    }

    let finalization = try #require(
      cacheBackgroundDelegate.finishDownload(task, in: backgroundSession, at: tempFile)
    )
    try await assetStarted.waitUnlessCancelled()

    let application = try #require(uiApplication as? FakeApplication)
    let finalizationTasks = application.taskIdentifiers(named: "cacheDownloadFinalization")
    #expect(finalizationTasks.count == 1)
    #expect(application.activeTaskCount == 1)

    cacheBackgroundDelegate.urlSessionDidFinishEvents(
      forBackgroundURLSession: backgroundSession
    )
    try await yieldForSpuriousAsyncWork()
    #expect(!completionCalled())

    assetRelease.signal()
    try await finalization.valueUnlessCancelled()
    try await Wait.until(
      { completionCalled() },
      { "Background completion never fired after finalization drained" }
    )
    #expect(!finalizationTasks.contains(where: application.hasActiveTask))
  }

  @Test("background completion waits for protected failure cleanup")
  func backgroundCompletionWaitsForProtectedFailureCleanup() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    try await repo.updateDownloading(podcastEpisode.id, downloading: true)

    let identifier = AppInfo.bundleIdentifier + ".cache.bg.test.\(UUID())"
    let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
    let backgroundSession = URLSession(configuration: configuration)
    defer { backgroundSession.invalidateAndCancel() }

    let task = backgroundSession.downloadTask(with: podcastEpisode.episode.mediaURL.rawValue)
    task.taskDescription = String(podcastEpisode.id.rawValue)

    let completionCalled = ThreadSafe(false)
    cacheBackgroundDelegate.store(id: URLSessionConfiguration.ID(identifier)) {
      completionCalled(true)
    }

    let fakeRepo = try #require(repo as? FakeRepo)
    let completedFetchCount = fakeRepo.completedEpisodeFetchCount()
    fakeRepo.episodeFetchHold.holdNext()

    cacheBackgroundDelegate.urlSession(
      backgroundSession,
      task: task as URLSessionTask,
      didCompleteWithError: InjectedRepoError()
    )
    try await fakeRepo.episodeFetchHold.waitForParked()

    let application = try #require(uiApplication as? FakeApplication)
    #expect(application.activeTaskCount == 1)

    cacheBackgroundDelegate.urlSessionDidFinishEvents(
      forBackgroundURLSession: backgroundSession
    )
    try await yieldForSpuriousAsyncWork()
    #expect(!completionCalled())

    fakeRepo.episodeFetchHold.release()
    try await fakeRepo.waitForEpisodeFetchCompleted(count: completedFetchCount + 1)
    try await Wait.until(
      { completionCalled() },
      { "Background completion never fired after failure cleanup drained" }
    )
    #expect(application.activeTaskCount == 0)
  }

  // downloading is cleared only after the cached filename is written, so a
  // request arriving mid-completion sees .caching and no-ops, not a duplicate.
  @Test("a request arriving mid-completion does not start a duplicate download")
  func requestMidCompletionDoesNotRestartDownload() async throws {
    let assetStarted = AsyncSemaphore(value: 0)
    let assetRelease = AsyncSemaphore(value: 0)
    await episodeAssetLoader.setDefaultHandler { _ in
      assetStarted.signal()
      try await assetRelease.waitUnlessCancelled()
      return (true, CMTime.seconds(30))
    }

    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.downloadToCache(podcastEpisode.id)

    // Drive completion concurrently; it parks in the gated asset load, before
    // the filename is written and flag cleared.
    let finish = Task { try await CacheHelpers.simulateBackgroundFinish(taskID) }
    try await assetStarted.waitUnlessCancelled()

    let duplicate = try await cacheManager.downloadToCache(for: podcastEpisode.id)
    #expect(duplicate == nil)

    assetRelease.signal()
    _ = try await finish.valueUnlessCancelled()
    try await CacheHelpers.waitForCached(podcastEpisode.id)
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
    let assetLoadStarted = AsyncSemaphore(value: 0)
    let finishAssetLoad = AsyncSemaphore(value: 0)
    let stagedFileURL = ThreadSafe<URL?>(nil)
    await episodeAssetLoader.setDefaultHandler { url in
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
    await episodeAssetLoader.setDefaultHandler { _ in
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

  @Test("finalization removes its destination when the episode row disappears")
  func finalizationRemovesDestinationAfterRowDisappears() async throws {
    let assetLoadStarted = AsyncSemaphore(value: 0)
    let finishAssetLoad = AsyncSemaphore(value: 0)
    await episodeAssetLoader.setDefaultHandler { _ in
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

    try await Container.shared.appDB().unsafeTestDB
      .write { db in
        try db.execute(
          sql: "DELETE FROM episode WHERE id = ?",
          arguments: [podcastEpisode.id]
        )
      }
    finishAssetLoad.signal()
    let temporaryURL = try await finish.valueUnlessCancelled()

    #expect(try await repo.episode(podcastEpisode.id) == nil)
    #expect(
      try fileManager.contentsOfDirectory(
        at: CachedURL.directory,
        includingPropertiesForKeys: nil,
        options: []
      )
      .isEmpty
    )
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

  // MARK: - OnDeck Observation

  @Test("episode set as onDeck gets cached")
  func episodeSetAsOnDeckGetsCached() async throws {
    let podcastEpisode = try await Create.podcastEpisode()

    try await PlayHelpers.load(podcastEpisode)

    try await CacheHelpers.waitForDownloading(podcastEpisode.id)
    let taskID = try await CacheHelpers.waitForDownloadTask(podcastEpisode.id)
    try await CacheHelpers.waitForResumed(taskID)

    let data = Data.random()
    let fileURL = try await CacheHelpers.simulateBackgroundFinish(taskID, data: data)
    try await CacheHelpers.waitForFileRemoved(fileURL)

    let cachedURL = try await CacheHelpers.waitForCached(podcastEpisode.id)
    try await CacheHelpers.waitForCachedFile(cachedURL)

    let actualData = try await CacheHelpers.cachedFileData(for: cachedURL)
    #expect(actualData == data)
  }

  // MARK: - OnDeck

  @Test("dequeue while onDeck does not clear cache")
  func dequeueWhileOnDeckDoesNotClearCache() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.unshiftToQueue(podcastEpisode.id)
    try await CacheHelpers.simulateBackgroundFinish(taskID)
    try await CacheHelpers.waitForCached(podcastEpisode.id)

    try await PlayHelpers.load(podcastEpisode)
    try await queue.dequeue(podcastEpisode.id)
    try await PlayHelpers.waitForQueue([])

    try await CacheHelpers.waitForCached(podcastEpisode.id)
  }

  @Test("clearCache does nothing if episode is currentEpisodeID")
  func clearCacheDoesNothingIfEpisodeIsCurrentEpisodeID() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.unshiftToQueue(podcastEpisode.id)
    try await CacheHelpers.simulateBackgroundFinish(taskID)
    try await CacheHelpers.waitForCached(podcastEpisode.id)

    try await PlayHelpers.load(podcastEpisode)

    #expect(try await cacheManager.clearCache(for: podcastEpisode.id) == nil)
    try await CacheHelpers.waitForCached(podcastEpisode.id)
  }

  // MARK: - downloadToCache

  @Test("downloadToCache begins download")
  func downloadToCacheBeginsDownload() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try #require(try await cacheManager.downloadToCache(for: podcastEpisode.id))
    try await CacheHelpers.waitForResumed(taskID)
    try await CacheHelpers.waitForDownloading(podcastEpisode.id)
  }

  @Test("downloadToCache does nothing if already caching")
  func downloadToCacheDoesNothingIfAlreadyCaching() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    try await CacheHelpers.downloadToCache(podcastEpisode.id)

    #expect(try await cacheManager.downloadToCache(for: podcastEpisode.id) == nil)
  }

  @Test("downloadToCache does nothing if already cached")
  func downloadToCacheDoesNothingIfAlreadyCached() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.downloadToCache(podcastEpisode.id)
    try await CacheHelpers.simulateBackgroundFinish(taskID)
    try await CacheHelpers.waitForCached(podcastEpisode.id)

    #expect(try await cacheManager.downloadToCache(for: podcastEpisode.id) == nil)
  }

  @Test("concurrent same-episode downloads create one task")
  func concurrentSameEpisodeDownloadsCreateOneTask() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let fakeRepo = try #require(repo as? FakeRepo)
    await fakeRepo.barrierNextPodcastEpisodeFetches(count: 2)

    async let firstTaskID = cacheManager.downloadToCache(for: podcastEpisode.id)
    async let secondTaskID = cacheManager.downloadToCache(for: podcastEpisode.id)
    let results = try await (firstTaskID, secondTaskID)
    let startedTaskIDs = [results.0, results.1].compactMap { $0 }

    let createdTaskCount = await session.allCreatedTasks.count
    #expect(startedTaskIDs.count == 1)
    #expect(createdTaskCount == 1)
    try await CacheHelpers.waitForResumed(try #require(startedTaskIDs.first))
  }

  @Test("multiple concurrent downloads are cached successfully")
  func multipleConcurrentDownloadsAreCachedSuccessfully() async throws {
    let (podcastEpisode1, podcastEpisode2) = try await Create.twoPodcastEpisodes()

    let taskID1 = try await CacheHelpers.downloadToCache(podcastEpisode1.id)
    let taskID2 = try await CacheHelpers.downloadToCache(podcastEpisode2.id)

    let data1 = Data.random()
    let fileURL1 = try await CacheHelpers.simulateBackgroundFinish(taskID1, data: data1)
    try await CacheHelpers.waitForFileRemoved(fileURL1)

    let data2 = Data.random()
    let fileURL2 = try await CacheHelpers.simulateBackgroundFinish(taskID2, data: data2)
    try await CacheHelpers.waitForFileRemoved(fileURL2)

    let cachedURL1 = try await CacheHelpers.waitForCached(podcastEpisode1.id)
    let cachedURL2 = try await CacheHelpers.waitForCached(podcastEpisode2.id)

    let actualData1 = try await CacheHelpers.cachedFileData(for: cachedURL1)
    let actualData2 = try await CacheHelpers.cachedFileData(for: cachedURL2)

    #expect(actualData1 == data1)
    #expect(actualData2 == data2)
  }

  // MARK: - clearCache

  @Test("clearCache stops in progress download")
  func clearCacheStopsInProgressDownload() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.downloadToCache(podcastEpisode.id)

    let clear = Task {
      try await cacheManager.clearCache(for: podcastEpisode.id)
    }
    try await CacheHelpers.awaitCancelled(taskID)
    try await CacheHelpers.simulateBackgroundFailure(taskID)

    _ = try await clear.valueUnlessCancelled()
    try await CacheHelpers.waitForNotDownloading(podcastEpisode.id)
  }

  @Test("clearCache cancels a replacement started while stale cleanup is finishing")
  func clearCacheCancelsReplacementStartedDuringStaleCleanup() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let originalTaskID = try await CacheHelpers.downloadToCache(podcastEpisode.id)
    let fakeRepo = try #require(repo as? FakeRepo)
    fakeRepo.downloadingFalseHold.holdNext()
    defer { fakeRepo.downloadingFalseHold.release() }

    let originalTerminal = Task {
      try await CacheHelpers.simulateBackgroundFailure(originalTaskID)
    }
    try await fakeRepo.downloadingFalseHold.waitForParked()
    let replacement = Task {
      try await cacheManager.downloadToCache(for: podcastEpisode.id)
    }

    fakeRepo.downloadingFalseHold.release()
    try await originalTerminal.valueUnlessCancelled()

    let replacementTaskID = try #require(try await replacement.valueUnlessCancelled())
    try await CacheHelpers.waitForResumed(replacementTaskID)

    let clear = Task {
      try await cacheManager.clearCache(for: podcastEpisode.id)
    }
    try await Wait.until(
      {
        let tasks = await self.session.downloadTasks()
        let originalCancelled = tasks[id: originalTaskID]?.isCancelled() == true
        let replacementCancelled = tasks[id: replacementTaskID]?.isCancelled() == true
        return originalCancelled || replacementCancelled
      },
      { "clearCache never cancelled an overlapping task" }
    )
    let overlappingTasks = session.downloadTasks()
    let originalCancelled = overlappingTasks[id: originalTaskID]?.isCancelled() == true
    let replacementCancelled = overlappingTasks[id: replacementTaskID]?.isCancelled() == true

    try await CacheHelpers.simulateBackgroundFailure(replacementTaskID)
    _ = try await clear.valueUnlessCancelled()

    #expect(!originalCancelled)
    #expect(replacementCancelled)
  }

  @Test("clearCache clears cached file")
  func clearCacheClearsCachedFile() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.downloadToCache(podcastEpisode.id)

    try await CacheHelpers.simulateBackgroundFinish(taskID)
    let cachedURL = try await CacheHelpers.waitForCached(podcastEpisode.id)
    try await CacheHelpers.waitForCachedFile(cachedURL)

    try await cacheManager.clearCache(for: podcastEpisode.id)
    try await CacheHelpers.waitForNotCached(podcastEpisode.id)
    try await CacheHelpers.waitForCachedFileRemoved(cachedURL)
  }

  @Test("clearCache releases only the target reference to a shared file")
  func clearCacheReleasesOnlyTargetSharedReference() async throws {
    let cachedFilename = "shared-manual-clear.mp3"
    let target = try await CacheHelpers.createCachedEpisode(
      title: "Clear Target",
      cachedFilename: cachedFilename
    )
    let survivor = try await CacheHelpers.createCachedEpisode(
      title: "Shared Survivor",
      cachedFilename: cachedFilename,
      saveInCache: true
    )
    let cachedURL = try #require(target.cachedURL)
    let cachedData = Data("shared cache".utf8)
    try await fileManager.writeData(cachedData, to: cachedURL.rawValue)

    let disposition = try await cacheManager.clearCache(for: target.id)

    #expect(disposition == .retained(cachedURL))
    #expect(try await repo.episode(target.id)?.cacheStatus == .uncached)
    #expect(try await repo.episode(survivor.id)?.cachedURL == cachedURL)
    #expect(try await fileManager.readData(from: cachedURL.rawValue) == cachedData)
  }

  @Test("clearCache preserves the file when releasing metadata fails")
  func clearCachePreservesFileWhenMetadataReleaseFails() async throws {
    let episode = try await CacheHelpers.createCachedEpisode(
      title: "Failed Metadata Release",
      cachedFilename: "failed-metadata-release.mp3"
    )
    let cachedURL = try #require(episode.cachedURL)
    let cachedData = Data("retained after database failure".utf8)
    try await fileManager.writeData(cachedData, to: cachedURL.rawValue)
    try await Container.shared.appDB().unsafeTestDB
      .write { db in
        try db.execute(
          sql: """
            CREATE TEMP TRIGGER fail_cache_reference_release
            BEFORE UPDATE OF cachedFilename ON episode
            WHEN OLD.id = \(episode.id.rawValue) AND NEW.cachedFilename IS NULL
            BEGIN
              SELECT RAISE(ABORT, 'simulated cache reference release failure');
            END
            """
        )
      }

    await #expect(throws: DatabaseError.self) {
      try await cacheManager.clearCache(for: episode.id)
    }

    #expect(try await repo.episode(episode.id)?.cachedURL == cachedURL)
    #expect(try await fileManager.readData(from: cachedURL.rawValue) == cachedData)
  }

  @Test("clearCache observes a shared reference committed during its episode fetch")
  func clearCacheObservesConcurrentSharedReference() async throws {
    let cachedFilename = "concurrent-shared-reference.mp3"
    let target = try await CacheHelpers.createCachedEpisode(
      title: "Concurrent Clear Target",
      cachedFilename: cachedFilename
    )
    let survivor = try await Create.podcastEpisode()
    let cachedURL = try #require(target.cachedURL)
    let cachedData = Data("concurrently retained cache".utf8)
    try await fileManager.writeData(cachedData, to: cachedURL.rawValue)
    let fakeRepo = try #require(repo as? FakeRepo)
    fakeRepo.episodeFetchHold.holdNext()
    let clear = Task {
      try await cacheManager.clearCache(for: target.id)
    }
    try await fakeRepo.episodeFetchHold.waitForParked()

    try await repo.updateCachedFilename(survivor.id, cachedFilename: cachedFilename)
    fakeRepo.episodeFetchHold.release()
    _ = try await clear.valueUnlessCancelled()

    #expect(try await repo.episode(target.id)?.cacheStatus == .uncached)
    #expect(try await repo.episode(survivor.id)?.cachedURL == cachedURL)
    #expect(try await fileManager.readData(from: cachedURL.rawValue) == cachedData)
  }

  @Test("concurrent final reference releases remove the shared file once")
  func concurrentFinalReferenceReleasesRemoveFileOnce() async throws {
    let episode = try await CacheHelpers.createCachedEpisode(
      title: "Concurrent Final Owner",
      cachedFilename: "concurrent-final-owner.mp3"
    )
    let cachedURL = try #require(episode.cachedURL)
    let fakeRepo = try #require(repo as? FakeRepo)
    fakeRepo.episodeFetchHold.holdNext()
    let firstClear = Task {
      try await cacheManager.clearCache(for: episode.id)
    }
    try await fakeRepo.episodeFetchHold.awaitParked()

    _ = try await cacheManager.clearCache(for: episode.id)
    fakeRepo.episodeFetchHold.release()
    _ = try await firstClear.valueUnlessCancelled()

    #expect(fileManager.removeItemCallCount(for: cachedURL.rawValue) == 1)
    #expect(try await repo.episode(episode.id)?.cacheStatus == .uncached)
    #expect(!fileManager.fileExists(at: cachedURL.rawValue))
  }

  @Test("clearCache protects only actively transcribing episodes")
  func clearCacheProtectsOnlyActivelyTranscribingEpisodes() async throws {
    let episode = try await CacheHelpers.createCachedEpisode(
      title: "Transcribing Episode",
      cachedFilename: "transcribing-episode.mp3"
    )
    let cachedURL = try #require(episode.cachedURL)
    try await transcriptionQueue.enqueue(episode.id)
    transcriptionQueue.setProgress(0, for: episode.id)

    #expect(try await cacheManager.clearCache(for: episode.id) == nil)
    #expect(fileManager.fileExists(at: cachedURL.rawValue))

    transcriptionQueue.clearProgress(for: episode.id)

    #expect(try await cacheManager.clearCache(for: episode.id) == .removed(cachedURL))
    #expect(!fileManager.fileExists(at: cachedURL.rawValue))
    #expect(try await repo.episode(episode.id)?.cacheStatus == .uncached)
  }

  @Test("clearCache preserves the cached row when file removal fails")
  func clearCachePreservesCachedRowWhenFileRemovalFails() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.downloadToCache(podcastEpisode.id)
    try await CacheHelpers.simulateBackgroundFinish(taskID)
    let cachedURL = try await CacheHelpers.waitForCached(podcastEpisode.id)
    try await CacheHelpers.waitForCachedFile(cachedURL)
    fileManager.setRemoveItemError(InjectedFileRemovalError(), for: cachedURL.rawValue)

    await #expect(throws: InjectedFileRemovalError.self) {
      try await cacheManager.clearCache(for: podcastEpisode.id)
    }

    let current = try #require(try await repo.episode(podcastEpisode.id))
    #expect(current.cachedURL == cachedURL)
    #expect(fileManager.fileExists(at: cachedURL.rawValue))
  }

  @Test("clearCache heals the cached row when the file is already missing")
  func clearCacheHealsCachedRowWhenFileAlreadyMissing() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.downloadToCache(podcastEpisode.id)
    try await CacheHelpers.simulateBackgroundFinish(taskID)
    let cachedURL = try await CacheHelpers.waitForCached(podcastEpisode.id)
    try await CacheHelpers.waitForCachedFile(cachedURL)
    try fileManager.removeItem(at: cachedURL.rawValue)

    let cleared = try await cacheManager.clearCache(for: podcastEpisode.id)

    #expect(cleared == .alreadyMissing(cachedURL))
    try await CacheHelpers.waitForNotCached(podcastEpisode.id)
  }

  @Test("clearCache does nothing if episode is queued")
  func clearCacheDoesNothingIfEpisodeIsQueued() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    try await CacheHelpers.unshiftToQueue(podcastEpisode.id)

    #expect(try await cacheManager.clearCache(for: podcastEpisode.id) == nil)
    try await CacheHelpers.waitForDownloading(podcastEpisode.id)
  }

  @Test("clearing cache of an uncached episode does nothing")
  func clearingCacheOfAnUncachedEpisodeDoesNothing() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    #expect(try await cacheManager.clearCache(for: podcastEpisode.id) == nil)
  }

  // MARK: - canClearCache

  @Test("canClearCache returns true for unqueued episode with no current episode")
  func canClearCacheReturnsTrueForUnqueuedEpisodeWithNoCurrentEpisode() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    #expect(CacheManager.canClearCache(podcastEpisode.episode))
  }

  @Test("canClearCache returns false for queued episode")
  func canClearCacheReturnsFalseForQueuedEpisode() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    try await queue.unshift(podcastEpisode.id)

    let episode = try #require(try await repo.episode(podcastEpisode.id))
    #expect(!CacheManager.canClearCache(episode))
  }

  @Test("canClearCache returns true when currentEpisodeID is a different episode")
  func canClearCacheReturnsTrueWhenCurrentEpisodeIDIsDifferent() async throws {
    let (podcastEpisode1, podcastEpisode2) = try await Create.twoPodcastEpisodes()
    sharedState.currentEpisodeID = podcastEpisode1.id

    #expect(CacheManager.canClearCache(podcastEpisode2.episode))
  }

  // MARK: - downloadToCache Edge Cases

  @Test("downloadToCache returns nil for nonexistent episode")
  func downloadToCacheReturnsNilForNonexistentEpisode() async throws {
    let result = try await cacheManager.downloadToCache(for: Episode.ID(rawValue: -999))
    #expect(result == nil)
  }

  // MARK: - clearCache Edge Cases

  @Test("clearCache returns nil for nonexistent episode")
  func clearCacheReturnsNilForNonexistentEpisode() async throws {
    let result = try await cacheManager.clearCache(for: Episode.ID(rawValue: -999))
    #expect(result == nil)
  }

  // MARK: - Queue Observation Deduplication

  @Test("re-queuing the same episode does not trigger a duplicate download")
  func requeueingSameEpisodeDoesNotTriggerDuplicateDownload() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.unshiftToQueue(podcastEpisode.id)
    try await CacheHelpers.simulateBackgroundFinish(taskID)
    try await CacheHelpers.waitForCached(podcastEpisode.id)

    // Dequeue and re-queue the same episode
    try await queue.dequeue(podcastEpisode.id)
    try await queue.unshift(podcastEpisode.id)

    // Should not start a new download since it's already cached
    #expect(try await cacheManager.downloadToCache(for: podcastEpisode.id) == nil)
  }

  // MARK: - OnDeck Deduplication

  @Test("changing onDeck to a different episode caches the new episode")
  func changingOnDeckToADifferentEpisodeCachesNewEpisode() async throws {
    let (podcastEpisode1, podcastEpisode2) = try await Create.twoPodcastEpisodes()

    try await PlayHelpers.load(podcastEpisode1)
    try await CacheHelpers.waitForDownloading(podcastEpisode1.id)
    let taskID1 = try await CacheHelpers.waitForDownloadTask(podcastEpisode1.id)
    try await CacheHelpers.waitForResumed(taskID1)

    try await PlayHelpers.load(podcastEpisode2)
    try await CacheHelpers.waitForDownloading(podcastEpisode2.id)
    let taskID2 = try await CacheHelpers.waitForDownloadTask(podcastEpisode2.id)
    try await CacheHelpers.waitForResumed(taskID2)

    #expect(taskID1 != taskID2)
  }

}

private struct InjectedRepoError: Error, Sendable {}
private struct InjectedFileRemovalError: Error, Sendable {}
