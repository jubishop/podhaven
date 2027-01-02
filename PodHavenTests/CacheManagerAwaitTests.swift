// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

@Suite("of CacheManager await-download API", .container, .timeLimit(.minutes(5)))
struct CacheManagerAwaitTests {
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.repo) private var repo

  private var fileManager: any FileManaging { Container.shared.fileManager() }
  private var session: FakeDataFetchable {
    Container.shared.fakeCacheManagerSession()
  }

  init() {
    cacheManager.start()
  }

  @Test("cachedURL(downloadingIfNeeded:) returns immediately for an already-cached episode")
  func returnsImmediatelyWhenCached() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.downloadToCache(podcastEpisode.id)
    try await CacheHelpers.simulateBackgroundFinish(taskID)
    let expected = try await CacheHelpers.waitForCached(podcastEpisode.id)

    let result = try await cacheManager.cachedURL(downloadingIfNeeded: podcastEpisode.id)
    #expect(result == expected)
  }

  @Test("cachedURL(downloadingIfNeeded:) starts a download and resolves when it completes")
  func startsDownloadAndResolvesOnCompletion() async throws {
    let podcastEpisode = try await Create.podcastEpisode()

    // Await before the download exists so the latch registers first.
    async let pending = cacheManager.cachedURL(downloadingIfNeeded: podcastEpisode.id)

    let taskID = try await CacheHelpers.waitForDownloadTask(podcastEpisode.id)
    try await CacheHelpers.waitForResumed(taskID)
    let data = Data.random()
    try await CacheHelpers.simulateBackgroundFinish(taskID, data: data)

    let resolved = try await pending
    let cachedURL = try #require(resolved)
    let actualData = try await CacheHelpers.cachedFileData(for: cachedURL)
    #expect(actualData == data)
  }

  @Test("cachedURL(downloadingIfNeeded:) resolves nil when the download fails")
  func resolvesNilOnFailure() async throws {
    let podcastEpisode = try await Create.podcastEpisode()

    async let pending = cacheManager.cachedURL(downloadingIfNeeded: podcastEpisode.id)

    let taskID = try await CacheHelpers.waitForDownloadTask(podcastEpisode.id)
    try await CacheHelpers.waitForResumed(taskID)
    try await CacheHelpers.simulateBackgroundFailure(taskID)

    let result = try await pending
    #expect(result == nil)
  }

  @Test("a cancelled awaiter does not strand a concurrent awaiter of the same episode")
  func cancelledAwaiterDoesNotStrandConcurrentAwaiter() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let episodeID = podcastEpisode.id
    let fakeRepo = try #require(repo as? FakeRepo)

    // An awaiter shares the per-episode latch by the time it re-reads the row.
    fakeRepo.episodeFetchHold.holdNext()
    let first = Task { try await cacheManager.cachedURL(downloadingIfNeeded: episodeID) }
    try await fakeRepo.episodeFetchHold.awaitParked()
    fakeRepo.episodeFetchHold.release()

    fakeRepo.episodeFetchHold.holdNext()
    let second = Task { try await cacheManager.cachedURL(downloadingIfNeeded: episodeID) }
    try await fakeRepo.episodeFetchHold.awaitParked()
    defer { fakeRepo.episodeFetchHold.release() }

    // Cancelling the first must not strand the second on the shared latch.
    first.cancel()
    await #expect(throws: CancellationError.self) {
      _ = try await first.valueUnlessCancelled()
    }
    fakeRepo.episodeFetchHold.release()

    let taskID = try await CacheHelpers.waitForDownloadTask(episodeID)
    try await CacheHelpers.simulateBackgroundFinish(taskID)

    let resolved = try await second.valueUnlessCancelled()
    let expected = try await CacheHelpers.waitForCached(episodeID)
    #expect(resolved == expected)
  }

  @Test("cachedURL(downloadingIfNeeded:) starts a fresh download after an earlier attempt failed")
  func recoversWithFreshDownloadAfterFailure() async throws {
    let podcastEpisode = try await Create.podcastEpisode()

    // First attempt fails and resolves nil; its latch is opened and removed.
    async let firstPending = cacheManager.cachedURL(downloadingIfNeeded: podcastEpisode.id)
    let failedTaskID = try await CacheHelpers.waitForDownloadTask(podcastEpisode.id)
    try await CacheHelpers.waitForResumed(failedTaskID)
    try await CacheHelpers.simulateBackgroundFailure(failedTaskID)
    let firstResult = try await firstPending
    #expect(firstResult == nil)

    // A later call starts a fresh download; the failed latch can't resolve it early.
    async let secondPending = cacheManager.cachedURL(downloadingIfNeeded: podcastEpisode.id)
    let okTaskID = try await CacheHelpers.waitForDownloadTask(podcastEpisode.id)
    try await CacheHelpers.waitForResumed(okTaskID)
    let data = Data.random()
    try await CacheHelpers.simulateBackgroundFinish(okTaskID, data: data)

    let resolved = try #require(try await secondPending)
    let actualData = try await CacheHelpers.cachedFileData(for: resolved)
    #expect(actualData == data)
  }

  @Test("a replacement waiter remains isolated after stale callback cleanup")
  func replacementWaiterRemainsIsolatedAfterStaleCallbackCleanup() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let episodeID = podcastEpisode.id
    let fakeRepo = try #require(repo as? FakeRepo)

    async let firstPending = cacheManager.cachedURL(downloadingIfNeeded: episodeID)
    let firstTaskID = try await CacheHelpers.waitForDownloadTask(episodeID)
    try await CacheHelpers.waitForResumed(firstTaskID)

    fakeRepo.downloadingFalseHold.holdNext()
    let finishFirst = Task {
      try await CacheHelpers.simulateBackgroundFailure(firstTaskID)
    }
    try await fakeRepo.downloadingFalseHold.awaitParked()

    fakeRepo.downloadingFalseHold.release()
    try await finishFirst.valueUnlessCancelled()
    #expect(try await firstPending == nil)

    fakeRepo.episodeFetchHold.holdNext()
    let replacement = Task {
      try await cacheManager.cachedURL(downloadingIfNeeded: episodeID)
    }

    let description = String(episodeID.rawValue)
    let replacementTaskID = try await Wait.forValue {
      session.downloadTasks()
        .first {
          $0.taskDescription == description && $0.taskID != firstTaskID
        }?
        .taskID
    }
    try await CacheHelpers.waitForResumed(replacementTaskID)
    try await fakeRepo.episodeFetchHold.awaitParked()

    fakeRepo.episodeFetchHold.holdNext()
    let cancelledPeer = Task {
      try await cacheManager.cachedURL(downloadingIfNeeded: episodeID)
    }
    try await fakeRepo.episodeFetchHold.awaitParked(count: 2)

    cancelledPeer.cancel()
    fakeRepo.episodeFetchHold.release()
    await #expect(throws: CancellationError.self) {
      _ = try await cancelledPeer.value
    }

    let data = Data.random()
    try await CacheHelpers.simulateBackgroundFinish(replacementTaskID, data: data)

    let resolved = try #require(try await replacement.valueUnlessCancelled())
    let actualData = try await CacheHelpers.cachedFileData(for: resolved)
    #expect(actualData == data)
  }

  @Test("cachedURL(downloadingIfNeeded:) re-downloads when the cached file is missing on disk")
  func redownloadsWhenCachedFileIsMissing() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let staleTaskID = try await CacheHelpers.downloadToCache(podcastEpisode.id)
    try await CacheHelpers.simulateBackgroundFinish(staleTaskID)
    let staleURL = try await CacheHelpers.waitForCached(podcastEpisode.id)

    // A cached row whose file is gone, e.g. a crash between clearCache's file
    // delete and its DB update.
    try fileManager.removeItem(at: staleURL.rawValue)

    async let pending = cacheManager.cachedURL(downloadingIfNeeded: podcastEpisode.id)

    let taskID = try await CacheHelpers.waitForDownloadTask(podcastEpisode.id)
    try await CacheHelpers.waitForResumed(taskID)
    let data = Data.random()
    try await CacheHelpers.simulateBackgroundFinish(taskID, data: data)

    let resolved = try #require(try await pending)
    let actualData = try await CacheHelpers.cachedFileData(for: resolved)
    #expect(actualData == data)
  }

  @Test("cachedURL(downloadingIfNeeded:) resolves a download that finishes as it re-reads the row")
  func resolvesDownloadFinishingDuringRowReread() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let episodeID = podcastEpisode.id
    let fakeRepo = try #require(repo as? FakeRepo)

    // The held read has already seen the row as downloading.
    fakeRepo.episodeFetchHold.holdNext()
    let pending = Task { try await cacheManager.cachedURL(downloadingIfNeeded: episodeID) }
    try await fakeRepo.episodeFetchHold.awaitParked()
    defer { fakeRepo.episodeFetchHold.release() }

    let taskID = try await CacheHelpers.waitForDownloadTask(episodeID)
    let data = Data.random()
    try await CacheHelpers.simulateBackgroundFinish(taskID, data: data)
    fakeRepo.episodeFetchHold.release()

    let resolved = try #require(try await pending.valueUnlessCancelled())
    let actualData = try await CacheHelpers.cachedFileData(for: resolved)
    #expect(actualData == data)
  }

  @Test("cachedURL(downloadingIfNeeded:) awaits a download reattached after relaunch")
  func awaitsReattachedDownloadWithoutLatch() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let episodeID = podcastEpisode.id
    let fakeRepo = try #require(repo as? FakeRepo)
    let taskID = try await reattachDownload(for: podcastEpisode)

    // cachedURL must adopt the live task by the time it re-reads the row, and
    // then suspend, not return a premature nil.
    fakeRepo.episodeFetchHold.holdNext()
    let pending = Task { try await cacheManager.cachedURL(downloadingIfNeeded: episodeID) }
    try await fakeRepo.episodeFetchHold.awaitParked()
    fakeRepo.episodeFetchHold.release()
    try #require(session.downloadTasks().map(\.taskID) == [taskID])

    let data = Data.random()
    try await CacheHelpers.simulateBackgroundFinish(taskID, data: data)

    let resolved = try #require(try await pending.valueUnlessCancelled())
    let actualData = try await CacheHelpers.cachedFileData(for: resolved)
    #expect(actualData == data)
  }

  @Test("cachedURL(downloadingIfNeeded:) adopts a download that finishes as it looks for the task")
  func adoptsReattachedDownloadFinishingDuringTaskLookup() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let episodeID = podcastEpisode.id
    let fakeRepo = try #require(repo as? FakeRepo)

    // Start-up can list the session's tasks too, so finish it before holding that call.
    try await cacheManager.startAndReconcile()
    let taskID = try await reattachDownload(for: podcastEpisode)

    session.allCreatedTasksHold.holdNext()
    let pending = Task { try await cacheManager.cachedURL(downloadingIfNeeded: episodeID) }
    try await session.allCreatedTasksHold.awaitParked()
    defer { session.allCreatedTasksHold.release() }

    // The session drops the finished task, whose finalization is still running.
    fakeRepo.episodeFetchHold.holdNext()
    let data = Data.random()
    let finish = Task { try await CacheHelpers.simulateBackgroundFinish(taskID, data: data) }
    try await fakeRepo.episodeFetchHold.awaitParked()
    defer { fakeRepo.episodeFetchHold.release() }

    // cachedURL has chosen its download by the time it re-reads the row.
    fakeRepo.episodeFetchHold.holdNext()
    session.allCreatedTasksHold.release()
    try await fakeRepo.episodeFetchHold.awaitParked(count: 2)
    try #require(session.downloadTasks().isEmpty, "The finished download started again")

    fakeRepo.episodeFetchHold.release()
    try await finish.valueUnlessCancelled()
    let resolved = try #require(try await pending.valueUnlessCancelled())
    let actualData = try await CacheHelpers.cachedFileData(for: resolved)
    #expect(actualData == data)
  }

  @Test("cachedURL(downloadingIfNeeded:) joins a download that another caller is starting")
  func joinsDownloadThatAnotherCallerIsStarting() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let episodeID = podcastEpisode.id
    let fakeRepo = try #require(repo as? FakeRepo)

    // Start-up can clear the row too, so finish it before claiming the download.
    try await cacheManager.startAndReconcile()

    // The row is claimed, but no task or attempt exists yet.
    fakeRepo.downloadClaimHold.holdNext()
    let starting = Task { try await cacheManager.downloadToCache(for: episodeID) }
    try await fakeRepo.downloadClaimHold.awaitParked()
    defer { fakeRepo.downloadClaimHold.release() }

    let pending = Task { try await cacheManager.cachedURL(downloadingIfNeeded: episodeID) }
    defer { pending.cancel() }
    try await CacheHelpers.allowTimeToClearDownloading(episodeID)

    // cachedURL has chosen its download by the time it re-reads the row.
    fakeRepo.episodeFetchHold.holdNext()
    fakeRepo.downloadClaimHold.release()
    let taskID = try #require(try await starting.valueUnlessCancelled())
    try await fakeRepo.episodeFetchHold.awaitParked()
    defer { fakeRepo.episodeFetchHold.release() }
    try #require(session.downloadTasks().map(\.taskID) == [taskID], "The download started twice")

    fakeRepo.episodeFetchHold.release()
    let data = Data.random()
    try await CacheHelpers.simulateBackgroundFinish(taskID, data: data)
    let resolved = try #require(try await pending.valueUnlessCancelled())
    let actualData = try await CacheHelpers.cachedFileData(for: resolved)
    #expect(actualData == data)
  }

  // Mimics a relaunch: a live reattached task with downloading == true, but no
  // attempt or latch in memory yet.
  private func reattachDownload(for podcastEpisode: PodcastEpisode) async throws
    -> URLSessionDownloadTask.ID
  {
    let task = session.createDownloadTask(
      with: URLRequest(url: podcastEpisode.episode.mediaURL.rawValue),
      taskDescription: String(podcastEpisode.id.rawValue)
    )
    task.resume()
    try await repo.updateDownloading(podcastEpisode.id, downloading: true)
    return task.taskID
  }
}
