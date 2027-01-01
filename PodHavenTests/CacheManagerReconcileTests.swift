// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import IdentifiedCollections
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Semaphore
import Tagged
import Testing

@testable import PodHaven

@Suite("of CacheManager stale-download reconciliation", .container, .timeLimit(.minutes(5)))
struct CacheManagerReconcileTests {
  @DynamicInjected(\.cacheBackgroundDelegate) private var cacheBackgroundDelegate
  @DynamicInjected(\.fakeEpisodeAssetLoader) private var episodeAssetLoader
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sharedState) private var sharedState

  private var fileManager: FakeFileManager {
    Container.shared.fakeFileManager()
  }
  private var session: FakeDataFetchable {
    Container.shared.fakeCacheManagerSession()
  }

  @Test("start() clears a stranded downloading flag but keeps a live download")
  func reconcilesStaleDownloadsOnStart() async throws {
    // A live download: a real task exists for it in the session.
    let live = try await Create.podcastEpisode()
    try await CacheHelpers.downloadToCache(live.id)

    // A stranded flag: downloading == true with no backing task (force-quit).
    let stale = try await Create.podcastEpisode()
    try await repo.updateDownloading(stale.id, downloading: true)

    cacheManager.start()

    try await CacheHelpers.waitForNotDownloading(stale.id)
    let liveEpisode = try await repo.episode(live.id)
    #expect(liveEpisode?.downloading == true)
  }

  @Test("start() keeps a download that another caller is starting")
  func keepsDownloadThatAnotherCallerIsStarting() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let episodeID = podcastEpisode.id
    let fakeRepo = try #require(repo as? FakeRepo)

    // The row is claimed, but no task or attempt exists yet.
    fakeRepo.downloadClaimHold.holdNext()
    let starting = Task { try await cacheManager.downloadToCache(for: episodeID) }
    try await fakeRepo.downloadClaimHold.awaitParked()
    defer { fakeRepo.downloadClaimHold.release() }

    cacheManager.start()
    try await CacheHelpers.allowTimeToClearDownloading(episodeID)
    fakeRepo.downloadClaimHold.release()
    let taskID = try #require(try await starting.valueUnlessCancelled())
    try await cacheManager.startAndReconcile()

    #expect(try await cacheManager.downloadToCache(for: episodeID) == nil)
    #expect(session.downloadTasks().map(\.taskID) == [taskID])
  }

  @Test("start() resumes a stranded download for the current episode")
  func resumesStrandedCurrentEpisodeOnStart() async throws {
    let podcastEpisode = try await Create.podcastEpisode()

    // Stranded flag (force-quit) on the currently-playing episode.
    try await repo.updateDownloading(podcastEpisode.id, downloading: true)
    sharedState.currentEpisodeID = podcastEpisode.id

    cacheManager.start()

    // Reconcile must clear the stale flag before the observer runs, so it
    // starts a real download instead of skipping it as "already caching".
    let taskID = try await CacheHelpers.waitForDownloadTask(podcastEpisode.id)
    try await CacheHelpers.waitForResumed(taskID)
  }

  @Test("start() preserves finalization after URLSession drops its completed task")
  func preservesFinalizationAfterCompletedTaskDisappears() async throws {
    let assetStarted = AsyncSemaphore(value: 0)
    let assetRelease = AsyncSemaphore(value: 0)
    await episodeAssetLoader.setDefaultHandler { _ in
      assetStarted.signal()
      try await assetRelease.waitUnlessCancelled()
      return (true, CMTime.seconds(30))
    }

    let finalizing = try await Create.podcastEpisode()
    let originalTaskID = try await CacheHelpers.downloadToCache(finalizing.id)
    let observerBootstrap = try await Create.podcastEpisode()
    let observerBarrier = try await Create.podcastEpisode()

    Container.shared.cacheManager.reset(.scope)
    let relaunchedCacheManager = Container.shared.cacheManager()

    async let finalization = CacheHelpers.simulateBackgroundFinish(originalTaskID)
    try await assetStarted.waitUnlessCancelled()
    #expect(session.downloadTasks()[id: originalTaskID] == nil)

    sharedState.currentEpisodeID = observerBootstrap.id
    relaunchedCacheManager.start()
    _ = try await CacheHelpers.waitForDownloadTask(observerBootstrap.id)

    sharedState.currentEpisodeID = finalizing.id
    sharedState.currentEpisodeID = observerBarrier.id
    _ = try await CacheHelpers.waitForDownloadTask(observerBarrier.id)

    let finalizingDescription = String(finalizing.id.rawValue)
    let outstandingTasks = session.downloadTasks()
    #expect(!outstandingTasks.contains { $0.taskDescription == finalizingDescription })

    assetRelease.signal()
    _ = try await finalization
    _ = try await CacheHelpers.waitForCached(finalizing.id)
  }

  // A recreated background session still lists a finished task whose events it
  // hasn't delivered yet; reconciliation must leave that row for the delivery.
  @Test("start() keeps a relaunched download that the session delivers afterward")
  func keepsRelaunchedDownloadDeliveredAfterReconcile() async throws {
    let restored = try await Create.podcastEpisode()
    let restoredTaskID = try await CacheHelpers.downloadToCache(restored.id)
    let observerBarrier = try await Create.podcastEpisode()

    Container.shared.cacheManager.reset(.scope)
    let relaunchedCacheManager = Container.shared.cacheManager()

    sharedState.currentEpisodeID = observerBarrier.id
    relaunchedCacheManager.start()
    _ = try await CacheHelpers.waitForDownloadTask(observerBarrier.id)

    let reconciledEpisode = try await repo.episode(restored.id)
    #expect(reconciledEpisode?.downloading == true)

    _ = try await CacheHelpers.simulateBackgroundFinish(restoredTaskID)
    _ = try await CacheHelpers.waitForCached(restored.id)
  }

  @Test("start() removes finished downloads stranded for over a day and nothing else")
  func removesStrandedFinishedDownloadsOnStart() async throws {
    let fileManager = self.fileManager
    Container.shared.fakeDate().freeze()
    let mediaURL = MediaURL(try #require(URL(string: "https://example.com/staged.mp3")))
    let podcastEpisode = try await Create.podcastEpisode(
      try Create.unsavedEpisode(mediaURL: mediaURL)
    )
    try await repo.updateDownloading(podcastEpisode.id, downloading: true)
    let stagedURL = ThreadSafe<URL?>(nil)
    await episodeAssetLoader.setDefaultHandler { url in
      stagedURL(url)
      return (true, CMTime.seconds(30))
    }
    let urlSession = URLSession(configuration: .ephemeral)
    defer { urlSession.invalidateAndCancel() }
    let downloadTask = urlSession.downloadTask(with: mediaURL.rawValue)
    downloadTask.taskDescription = String(podcastEpisode.id.rawValue)
    let downloadedURL = TestFiles.uniqueURL()
    try await fileManager.writeData(Data.random(), to: downloadedURL)

    let downloadDelegate: any URLSessionDownloadDelegate = cacheBackgroundDelegate
    downloadDelegate.urlSession(
      urlSession,
      downloadTask: downloadTask,
      didFinishDownloadingTo: downloadedURL
    )
    _ = try await CacheHelpers.waitForCached(podcastEpisode.id)

    let stagingDirectory = try #require(stagedURL()).deletingLastPathComponent()
    #expect(
      stagingDirectory.deletingLastPathComponent().standardizedFileURL.path
        == fileManager.temporaryDirectory.standardizedFileURL.path
    )
    let stranded = stagingDirectory.appendingPathComponent("\(UUID().uuidString).mp3")
    let recent = stagingDirectory.appendingPathComponent("\(UUID().uuidString).mp3")
    let otherTemporaryFile = fileManager.temporaryDirectory
      .appendingPathComponent("\(UUID().uuidString).mp3")
    try await writeFile(at: stranded, age: CacheManager.strandedDownloadAge + .seconds(1))
    try await writeFile(at: recent, age: CacheManager.strandedDownloadAge - .minutes(1))
    try await writeFile(at: otherTemporaryFile, age: CacheManager.strandedDownloadAge * 2)

    cacheManager.start()
    // The startup pass excludes the cache directory from backup last.
    try await Wait.until(
      { try fileManager.isExcludedFromBackup(CachedURL.directory) },
      { "The startup pass never finished" }
    )

    #expect(!fileManager.fileExists(at: stranded))
    #expect(fileManager.fileExists(at: recent))
    #expect(fileManager.fileExists(at: otherTemporaryFile))
  }

  private func writeFile(at url: URL, age: Duration) async throws {
    try await fileManager.writeData(Data.random(), to: url)
    fileManager.setAddedToDirectoryDate(
      Container.shared.fakeDate().now.addingTimeInterval(-age.asTimeInterval),
      for: url
    )
  }
}
