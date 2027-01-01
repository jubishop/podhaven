// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import FactoryTesting
import Foundation
import Logging
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("of CachePurger tests", .container)
@MainActor class CachePurgerTests {
  @DynamicInjected(\.bgTaskScheduler) private var bgTaskScheduler
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.cachePurger) private var cachePurger
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sleeper) private var sleeper
  @DynamicInjected(\.stateManager) private var stateManager
  @DynamicInjected(\.transcriptionQueue) private var transcriptionQueue
  @DynamicInjected(\.uiApplication) private var uiApplication
  @DynamicInjected(\.userSettings) private var userSettings

  private var application: FakeApplication { uiApplication as! FakeApplication }
  private var fakeBGTaskScheduler: FakeBGTaskScheduler {
    bgTaskScheduler as! FakeBGTaskScheduler
  }
  private var fakeSleeper: FakeSleeper { sleeper as! FakeSleeper }
  private var fileManager: FakeFileManager {
    Container.shared.fileManager() as! FakeFileManager
  }

  private struct WeakContainer: Sendable {
    weak let container: Container?
  }

  private nonisolated static let purgeTaskName = "cachePurge"

  // A launch's CacheManager creates the cache directory before any purge.
  init() throws {
    try fileManager.createDirectory(at: CacheManager.cacheDirectory)
  }

  // MARK: - Background Scheduling Tests

  @Test("register installs a processing task handler and schedules the initial purge task")
  func registerInstallsProcessingTaskHandlerAndSchedulesInitialTask() throws {
    let fakeBGTaskScheduler = fakeBGTaskScheduler

    cachePurger.register()

    let registration = try #require(fakeBGTaskScheduler.registrations.first)
    let submission = try #require(fakeBGTaskScheduler.submissions.first)

    #expect(fakeBGTaskScheduler.registrations.count == 1)
    #expect(fakeBGTaskScheduler.submissions.count == 1)
    #expect(registration.identifier == submission.identifier)
    #expect(submission.isProcessing == true)
    #expect(submission.requiresNetworkConnectivity == false)
  }

  @Test("launching the registered background task runs a purge and completes successfully")
  func launchingRegisteredBackgroundTaskRunsPurge() async throws {
    let fakeBGTaskScheduler = fakeBGTaskScheduler
    let fakeFileManager = fileManager
    let danglingFileURL = CacheManager.cacheDirectory.appendingPathComponent("background-purge.mp3")
    let danglingData = Data(count: 1024 * 1024)

    try await fakeFileManager.writeData(danglingData, to: danglingFileURL)
    #expect(fakeFileManager.fileExists(at: danglingFileURL))

    cachePurger.register()

    let identifier = try #require(fakeBGTaskScheduler.submissions.first?.identifier)
    let task = try #require(fakeBGTaskScheduler.launchTask(withIdentifier: identifier))

    try await Wait.until(
      { !fakeFileManager.fileExists(at: danglingFileURL) },
      { "Expected launched background purge to remove the dangling cache file" }
    )
    try await Wait.until(
      { task.completionResults == [true] },
      {
        "Expected launched background purge to complete successfully, got \(task.completionResults)"
      }
    )
    #expect(fakeBGTaskScheduler.submissions.count == 2)
  }

  @Test("backgrounding schedules the next purge task")
  func backgroundingSchedulesNextPurgeTask() throws {
    let fakeBGTaskScheduler = fakeBGTaskScheduler
    cachePurger.register()
    fakeBGTaskScheduler.setPendingIdentifiers([])
    let initialSubmissionCount = fakeBGTaskScheduler.submissions.count

    cachePurger.handleScenePhaseChange(to: .background)

    let submission = try #require(fakeBGTaskScheduler.submissions.last)
    #expect(fakeBGTaskScheduler.submissions.count == initialSubmissionCount + 1)
    #expect(submission.isProcessing == true)
    #expect(submission.requiresNetworkConnectivity == false)
  }

  @Test("active scene phase does not schedule a purge task")
  func activeScenePhaseDoesNotSchedulePurgeTask() {
    let fakeBGTaskScheduler = fakeBGTaskScheduler
    cachePurger.register()
    fakeBGTaskScheduler.setPendingIdentifiers([])
    let initialSubmissionCount = fakeBGTaskScheduler.submissions.count

    cachePurger.handleScenePhaseChange(to: .active)

    #expect(fakeBGTaskScheduler.submissions.count == initialSubmissionCount)
    #expect(fakeBGTaskScheduler.pendingIdentifiers.isEmpty)
  }

  @Test("repeated background transitions do not enqueue duplicate pending purge tasks")
  func repeatedBackgroundTransitionsDoNotEnqueueDuplicatePendingTasks() {
    let fakeBGTaskScheduler = fakeBGTaskScheduler
    cachePurger.register()
    fakeBGTaskScheduler.setPendingIdentifiers([])
    let initialSubmissionCount = fakeBGTaskScheduler.submissions.count

    cachePurger.handleScenePhaseChange(to: .background)
    cachePurger.handleScenePhaseChange(to: .background)

    #expect(fakeBGTaskScheduler.submissions.count == initialSubmissionCount + 1)
    #expect(fakeBGTaskScheduler.pendingIdentifiers.count == 1)
  }

  // MARK: - Triggered Purge Tests

  @Test("lowering the cache size limit purges without a background processing task")
  func loweringCacheSizeLimitPurgesWithoutProcessingTask() async throws {
    let olderDownload = try await CacheHelpers.createCachedEpisode(
      title: "Older Download",
      cachedFilename: "older-download.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.4),
      downloadDate: Date.now.addingTimeInterval(-2 * 24 * 60 * 60)
    )
    let newerDownload = try await CacheHelpers.createCachedEpisode(
      title: "Newer Download",
      cachedFilename: "newer-download.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.4),
      downloadDate: Date.now.addingTimeInterval(-1 * 24 * 60 * 60)
    )
    let olderCachedURL = try #require(olderDownload.cachedURL)
    cachePurger.start()

    userSettings.$cacheSizeLimitGB.new(userSettings.cacheSizeLimitGB / 2)
    try await fakeSleeper.waitForSleepRequests(for: CachePurger.purgeDelay)
    await fakeSleeper.advanceTime(by: CachePurger.purgeDelay)

    try await CacheHelpers.waitForCachedFileRemoved(olderCachedURL)
    #expect(try await repo.episode(olderDownload.id)?.cacheStatus == .uncached)
    #expect(try await repo.episode(newerDownload.id)?.cacheStatus == .cached)
    #expect(fakeBGTaskScheduler.registrations.isEmpty)
  }

  @Test("a finished download purges without a background processing task")
  func finishedDownloadPurgesWithoutProcessingTask() async throws {
    let olderDownload = try await CacheHelpers.createCachedEpisode(
      title: "Older Download",
      cachedFilename: "older-download.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.6),
      downloadDate: Date.now.addingTimeInterval(-24 * 60 * 60)
    )
    let olderCachedURL = try #require(olderDownload.cachedURL)
    stateManager.start()
    cacheManager.start()
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.unshiftToQueue(podcastEpisode.id)

    try await CacheHelpers.simulateBackgroundFinish(
      taskID,
      data: Data(count: Int(Double(cachePurger.cacheSizeLimit) * 0.6))
    )
    try await CacheHelpers.waitForCached(podcastEpisode.id)
    try await fakeSleeper.waitForSleepRequests(for: CachePurger.purgeDelay)
    await fakeSleeper.advanceTime(by: CachePurger.purgeDelay)

    try await CacheHelpers.waitForCachedFileRemoved(olderCachedURL)
    #expect(try await repo.episode(olderDownload.id)?.cacheStatus == .uncached)
    #expect(try await repo.episode(podcastEpisode.id)?.cacheStatus == .cached)
    #expect(fakeBGTaskScheduler.registrations.isEmpty)
  }

  @Test("a background download holds a background task until its purge finishes")
  func backgroundDownloadHoldsBackgroundTaskUntilPurgeFinishes() async throws {
    let application = application
    let fakeRepo = try #require(repo as? FakeRepo)
    application.applicationState = .background
    let heldDuringPurge = ThreadSafe<[UIBackgroundTaskIdentifier]?>(nil)
    await fakeRepo.beforeNextCachedEpisodesFetch { @MainActor [application] in
      heldDuringPurge(
        application.taskIdentifiers(named: Self.purgeTaskName).filter(application.hasActiveTask)
      )
    }

    let olderCachedURL = try await finishDownloadOverCacheLimit()

    let purgeTask = try purgeTask()
    #expect(application.hasActiveTask(identifier: purgeTask))
    #expect(heldDuringPurge() == nil)
    let finalizationTask = try #require(
      application.taskIdentifiers(named: "cacheDownloadFinalization").first
    )
    let purgeTaskBegan = try #require(
      application.calls(of: MethodCall<String?>.self)
        .first { $0.parameters == Self.purgeTaskName }
    )
    let finalizationTaskEnded = try #require(
      application.calls(of: MethodCall<Int>.self)
        .first { $0.parameters == finalizationTask.rawValue }
    )
    #expect(purgeTaskBegan.callOrder < finalizationTaskEnded.callOrder)

    try await advancePastPurgeDelay()

    try await CacheHelpers.waitForCachedFileRemoved(olderCachedURL)
    try await waitForEnd(of: purgeTask)
    #expect(heldDuringPurge() == [purgeTask])
  }

  @Test("a burst of downloads holds one background task and runs one purge")
  func downloadBurstHoldsOneBackgroundTaskAndRunsOnePurge() async throws {
    let fakeRepo = try #require(repo as? FakeRepo)
    application.applicationState = .background
    let olderDownload = try await CacheHelpers.createCachedEpisode(
      title: "Older Download",
      cachedFilename: "older-download.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.6),
      downloadDate: Date.now.addingTimeInterval(-24 * 60 * 60)
    )
    let olderCachedURL = try #require(olderDownload.cachedURL)
    stateManager.start()
    cacheManager.start()
    let (firstEpisode, secondEpisode) = try await Create.twoPodcastEpisodes()
    let taskIDs = [
      try await CacheHelpers.unshiftToQueue(firstEpisode.id),
      try await CacheHelpers.unshiftToQueue(secondEpisode.id),
    ]

    for taskID in taskIDs {
      try await CacheHelpers.simulateBackgroundFinish(
        taskID,
        data: Data(count: Int(Double(cachePurger.cacheSizeLimit) * 0.3))
      )
    }
    // The second download's schedule re-arms the purge delay.
    try await fakeSleeper.waitForRequestedSleeps(for: CachePurger.purgeDelay, count: 2)
    await fakeSleeper.advanceTime(by: CachePurger.purgeDelay)

    try await CacheHelpers.waitForCachedFileRemoved(olderCachedURL)
    try await waitForEnd(of: try purgeTask())
    _ = try fakeRepo.expectCalls(methodName: "cachedEpisodes", count: 1)
  }

  @Test("an expired background task leaves its purge scheduled")
  func expiredBackgroundTaskLeavesPurgeScheduled() async throws {
    application.applicationState = .background
    let olderCachedURL = try await finishDownloadOverCacheLimit()
    let expiredTask = try purgeTask()

    application.expireAllTasks()
    #expect(!application.hasActiveTask(identifier: expiredTask))
    try await advancePastPurgeDelay()

    try await CacheHelpers.waitForCachedFileRemoved(olderCachedURL)
  }

  @Test("a purge scheduled after its background task expires holds one only once time is renewed")
  func purgeScheduledAfterExpirationWaitsForRenewedTime() async throws {
    application.applicationState = .background
    let olderCachedURL = try await finishDownloadOverCacheLimit()
    let expiredTask = try purgeTask()
    application.backgroundTimeRemaining = 5
    application.expireAllTasks()

    cachePurger.schedulePurge()
    #expect(application.activeTaskCount == 0)

    application.backgroundTimeRemaining = 30
    cachePurger.schedulePurge()
    let renewedTask = try #require(
      application.taskIdentifiers(named: Self.purgeTaskName).last
    )
    #expect(renewedTask != expiredTask)
    #expect(application.hasActiveTask(identifier: renewedTask))

    try await advancePastPurgeDelay()

    try await CacheHelpers.waitForCachedFileRemoved(olderCachedURL)
    try await waitForEnd(of: renewedTask)
  }

  @Test("a purge scheduled once its test's time has ended leaves no background task held")
  func purgeScheduledAfterTimeEndsHoldsNoBackgroundTask() async throws {
    let finishedTest = ThreadSafe<(container: WeakContainer, application: FakeApplication)?>(nil)
    try await ContainerTrait<Container>.container
      .provideScope(for: try #require(Test.current), testCase: Test.Case.current) {
        @MainActor @Sendable in
        let application = try #require(Container.shared.uiApplication() as? FakeApplication)
        finishedTest((WeakContainer(container: Container.shared), application))
        try #require(Container.shared.sleeper() as? FakeSleeper).end()
        Container.shared.cachePurger().schedulePurge()
      }

    // The application's expiration handler keeps a held task alive, so it can't stop the process
    // when the container is released.
    let (released, application) = try #require(finishedTest())
    defer { application.expireAllTasks() }
    try await Wait.until(
      { released.container == nil },
      { "Expected the finished test's container to be released" }
    )
    #expect(application.taskIdentifiers(named: Self.purgeTaskName).count == 1)
    #expect(application.activeTaskCount == 0)
  }

  // MARK: - Cache Size Calculation Tests

  @Test("executePurge does nothing when cache is below limit")
  func executePurgeDoesNothingWhenCacheBelowLimit() async throws {
    // Create a small cached episode (under 500 MB limit)
    let episode = try await CacheHelpers.createCachedEpisode(
      title: "Small Episode",
      cachedFilename: "small.mp3",
      dataSize: 10 * 1024 * 1024  // 10 MB
    )

    try await cachePurger.executePurge()

    // Episode should still be cached
    let updatedEpisode = try await repo.episode(episode.id)
    #expect(updatedEpisode?.cacheStatus == .cached)
  }

  @Test("executePurge removes finished episodes by earliest finishDate")
  func executePurgeRemovesFinishedEpisodesByEarliestFinishDate() async throws {
    let fourDaysAgo = Date.now.addingTimeInterval(-4 * 24 * 60 * 60)
    let threeDaysAgo = Date.now.addingTimeInterval(-3 * 24 * 60 * 60)

    // Create episodes that exceed cache limit
    let oldPlayed1 = try await CacheHelpers.createCachedEpisode(
      title: "Old Played 1",
      cachedFilename: "old-played-1.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.4),
      finishDate: fourDaysAgo
    )

    let _ = try await CacheHelpers.createCachedEpisode(
      title: "Old Played 2",
      cachedFilename: "old-played-2.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.4),
      finishDate: threeDaysAgo
    )

    let recentUnplayed = try await CacheHelpers.createCachedEpisode(
      title: "Recent Unplayed",
      cachedFilename: "recent-unplayed.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.4),
    )

    try await cachePurger.executePurge()

    // Earliest completion date should be deleted first
    let updatedOldPlayed1 = try await repo.episode(oldPlayed1.id)
    #expect(updatedOldPlayed1?.cacheStatus == .uncached)

    // Unfinished episode should still be cached
    let updatedRecentUnplayed = try await repo.episode(recentUnplayed.id)
    #expect(updatedRecentUnplayed?.cacheStatus == .cached)
  }

  @Test("executePurge removes unfinished episodes after finished ones")
  func executePurgeRemovesUnfinishedEpisodesAfterFinishedOnes() async throws {
    let fourDaysAgo = Date.now.addingTimeInterval(-4 * 24 * 60 * 60)
    let fiveDaysAgo = Date.now.addingTimeInterval(-5 * 24 * 60 * 60)

    let oldUnplayed = try await CacheHelpers.createCachedEpisode(
      title: "Old Unplayed",
      cachedFilename: "old-unplayed.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.6),
      downloadDate: fiveDaysAgo
    )

    let oldPlayed = try await CacheHelpers.createCachedEpisode(
      title: "Old Played",
      cachedFilename: "old-played.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.6),
      finishDate: fourDaysAgo,
      downloadDate: Date.now
    )

    let recentUnplayed = try await CacheHelpers.createCachedEpisode(
      title: "Recent Unplayed",
      cachedFilename: "recent-unplayed.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.6),
      downloadDate: fourDaysAgo
    )

    try await cachePurger.executePurge()

    #expect(try await repo.episode(oldPlayed.id)?.cacheStatus == .uncached)
    #expect(try await repo.episode(oldUnplayed.id)?.cacheStatus == .uncached)
    #expect(try await repo.episode(recentUnplayed.id)?.cacheStatus == .cached)
  }

  @Test("executePurge removes unfinished episodes oldest download first, whatever their pubDate")
  func executePurgeOrdersUnfinishedDeletionsByDownloadDate() async throws {
    let twoDaysAgo = Date.now.addingTimeInterval(-2 * 24 * 60 * 60)
    let fiveDaysAgo = Date.now.addingTimeInterval(-5 * 24 * 60 * 60)

    let oldEpisodeJustDownloaded = try await CacheHelpers.createCachedEpisode(
      title: "Old Episode Just Downloaded",
      cachedFilename: "old-episode-just-downloaded.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.4),
      pubDate: fiveDaysAgo,
      downloadDate: Date.now
    )

    let newEpisodeDownloadedEarlier = try await CacheHelpers.createCachedEpisode(
      title: "New Episode Downloaded Earlier",
      cachedFilename: "new-episode-downloaded-earlier.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.4),
      pubDate: Date.now,
      downloadDate: twoDaysAgo
    )

    let middleEpisode = try await CacheHelpers.createCachedEpisode(
      title: "Middle Episode",
      cachedFilename: "middle-episode.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.4),
      pubDate: twoDaysAgo,
      downloadDate: Date.now.addingTimeInterval(-24 * 60 * 60)
    )

    try await cachePurger.executePurge()

    #expect(try await repo.episode(newEpisodeDownloadedEarlier.id)?.cacheStatus == .uncached)
    #expect(try await repo.episode(oldEpisodeJustDownloaded.id)?.cacheStatus == .cached)
    #expect(try await repo.episode(middleEpisode.id)?.cacheStatus == .cached)
  }

  @Test("executePurge does not remove queued episodes")
  func executePurgeDoesNotRemoveQueuedEpisodes() async throws {
    let fourDaysAgo = Date.now.addingTimeInterval(-4 * 24 * 60 * 60)

    // Create episodes that exceed cache limit
    let queuedOldPlayed = try await CacheHelpers.createCachedEpisode(
      title: "Queued Old Played",
      cachedFilename: "queued-old-played.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.6),
      finishDate: fourDaysAgo
    )

    let unqueuedOldPlayed = try await CacheHelpers.createCachedEpisode(
      title: "Unqueued Old Played",
      cachedFilename: "unqueued-old-played.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.6),
      finishDate: fourDaysAgo
    )

    // Queue one of the episodes
    try await queue.unshift(queuedOldPlayed.id)

    try await cachePurger.executePurge()

    // Queued episode should still be cached
    let updatedQueued = try await repo.episode(queuedOldPlayed.id)
    #expect(updatedQueued?.cacheStatus == .cached)

    // Unqueued episode should be deleted
    let updatedUnqueued = try await repo.episode(unqueuedOldPlayed.id)
    #expect(updatedUnqueued?.cacheStatus == .uncached)
  }

  @Test("executePurge protects active transcription but can remove waiting transcription")
  func executePurgeProtectsActiveTranscriptionButCanRemoveWaitingTranscription() async throws {
    let fiveDaysAgo = Date.now.addingTimeInterval(-5 * 24 * 60 * 60)
    let fourDaysAgo = Date.now.addingTimeInterval(-4 * 24 * 60 * 60)

    let activeEpisode = try await CacheHelpers.createCachedEpisode(
      title: "Active Transcription",
      cachedFilename: "active-transcription.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.6),
      finishDate: fiveDaysAgo
    )
    let waitingEpisode = try await CacheHelpers.createCachedEpisode(
      title: "Waiting Transcription",
      cachedFilename: "waiting-transcription.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.6),
      finishDate: fourDaysAgo
    )
    try await transcriptionQueue.enqueue(activeEpisode.id)
    try await transcriptionQueue.enqueue(waitingEpisode.id)
    transcriptionQueue.setProgress(0, for: activeEpisode.id)

    try await cachePurger.executePurge()

    #expect(try await repo.episode(activeEpisode.id)?.cacheStatus == .cached)
    #expect(try await repo.episode(waitingEpisode.id)?.cacheStatus == .uncached)
  }

  @Test("executePurge counts bytes only when a shared file is removed")
  func executePurgeCountsOnlyRemovedSharedFileBytes() async throws {
    let fiveDaysAgo = Date.now.addingTimeInterval(-5 * 24 * 60 * 60)
    let fourDaysAgo = Date.now.addingTimeInterval(-4 * 24 * 60 * 60)
    let sharedFilename = "shared-purge.mp3"
    let sharedSize = Int(Double(cachePurger.cacheSizeLimit) * 0.6)
    let protectedOwner = try await CacheHelpers.createCachedEpisode(
      title: "Protected Shared Owner",
      cachedFilename: sharedFilename,
      dataSize: sharedSize,
      saveInCache: true
    )
    let eligibleDuplicate = try await CacheHelpers.createCachedEpisode(
      title: "Eligible Shared Duplicate",
      cachedFilename: sharedFilename,
      dataSize: sharedSize,
      finishDate: fiveDaysAgo
    )
    let independentEpisode = try await CacheHelpers.createCachedEpisode(
      title: "Independent Purge Candidate",
      cachedFilename: "independent-purge.mp3",
      dataSize: sharedSize,
      finishDate: fourDaysAgo
    )
    let sharedURL = try #require(protectedOwner.cachedURL)

    try await cachePurger.executePurge()

    #expect(try await repo.episode(eligibleDuplicate.id)?.cacheStatus == .uncached)
    #expect(try await repo.episode(protectedOwner.id)?.cachedURL == sharedURL)
    #expect(fileManager.fileExists(at: sharedURL.rawValue))
    #expect(try await repo.episode(independentEpisode.id)?.cacheStatus == .uncached)
  }

  @Test("executePurge stops deleting when cache size is below limit")
  func executePurgeStopsDeletingWhenCacheSizeBelowLimit() async throws {
    let fourDaysAgo = Date.now.addingTimeInterval(-4 * 24 * 60 * 60)
    let threeDaysAgo = Date.now.addingTimeInterval(-3 * 24 * 60 * 60)

    // Create episodes that slightly exceed cache limit
    let oldPlayed1 = try await CacheHelpers.createCachedEpisode(
      title: "Old Played 1",
      cachedFilename: "old-played-1.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.6),
      finishDate: fourDaysAgo
    )

    let oldPlayed2 = try await CacheHelpers.createCachedEpisode(
      title: "Old Played 2",
      cachedFilename: "old-played-2.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.6),
      finishDate: threeDaysAgo
    )

    try await cachePurger.executePurge()

    // Should only delete enough to get below limit
    // First episode should be deleted
    let updatedOldPlayed1 = try await repo.episode(oldPlayed1.id)
    #expect(updatedOldPlayed1?.cacheStatus == .uncached)

    // Second episode should still be cached since we're now below limit
    let updatedOldPlayed2 = try await repo.episode(oldPlayed2.id)
    #expect(updatedOldPlayed2?.cacheStatus == .cached)
  }

  @Test("executePurge handles empty cache directory")
  func executePurgeHandlesEmptyCacheDirectory() async throws {
    let problems = try await LogCapture.withSink { sink in
      try await cachePurger.executePurge()
      return sink.captured().filter { $0.label == "Cache/purger" && $0.level >= .warning }
    }

    #expect(problems.isEmpty)
    #expect(try fileManager.contentsOfDirectory(at: CacheManager.cacheDirectory).isEmpty)
  }

  @Test("executePurge logs missing cached file at debug during size-based purge")
  func executePurgeLogsMissingCachedFileAtDebugDuringSizeBasedPurge() async throws {
    try await LogCapture.withSink { sink in
      let fiveDaysAgo = Date.now.addingTimeInterval(-5 * 24 * 60 * 60)
      let fourDaysAgo = Date.now.addingTimeInterval(-4 * 24 * 60 * 60)

      let missingFileEpisode = try await CacheHelpers.createCachedEpisode(
        title: "Episode With Missing File",
        cachedFilename: "missing-during-purge.mp3",
        dataSize: Int(Double(cachePurger.cacheSizeLimit) * 1.2),
        finishDate: fiveDaysAgo
      )

      let _ = try await CacheHelpers.createCachedEpisode(
        title: "Episode To Purge",
        cachedFilename: "purge-target.mp3",
        dataSize: Int(Double(cachePurger.cacheSizeLimit) * 1.2),
        finishDate: fourDaysAgo
      )

      if let cachedURL = missingFileEpisode.cachedURL {
        try fileManager.removeItem(at: cachedURL.rawValue)
      }

      try await cachePurger.executePurge()

      let missingFileLogs = sink.captured()
        .filter {
          $0.label == "Cache/purger"
            && $0.message.contains("cached file already missing for")
        }
      #expect(!missingFileLogs.isEmpty)
      #expect(missingFileLogs.allSatisfy { $0.level == .debug })
    }
  }

  @Test("executePurge logs unexpected fileSize failures at error")
  func executePurgeLogsUnexpectedFileSizeFailuresAtError() async throws {
    try await LogCapture.withSink { sink in
      let fourDaysAgo = Date.now.addingTimeInterval(-4 * 24 * 60 * 60)

      let episode = try await CacheHelpers.createCachedEpisode(
        title: "Episode With File Size Failure",
        cachedFilename: "file-size-failure.mp3",
        dataSize: Int(Double(cachePurger.cacheSizeLimit) * 1.2),
        finishDate: fourDaysAgo
      )

      if let cachedURL = episode.cachedURL {
        fileManager.setFileSizeError(
          TestError.simulatedFailure,
          for: cachedURL.rawValue,
          afterSuccessfulCalls: 1
        )
      }

      try await cachePurger.executePurge()

      let fileSizeErrorLogs = sink.captured()
        .filter {
          $0.label == "Cache/purger"
            && $0.message.contains("failed to get file size for")
            && $0.level == .error
        }
      #expect(fileSizeErrorLogs.count == 1)
    }
  }

  @Test("executePurge tolerates a missing file during cache size calculation")
  func executePurgeToleratesMissingFileDuringCacheSizeCalculation() async throws {
    try await LogCapture.withSink { sink in
      let fourDaysAgo = Date.now.addingTimeInterval(-4 * 24 * 60 * 60)

      let episode = try await CacheHelpers.createCachedEpisode(
        title: "Episode Vanishing During Size Calculation",
        cachedFilename: "vanishing-during-size-calc.mp3",
        dataSize: Int(Double(cachePurger.cacheSizeLimit) * 1.2),
        finishDate: fourDaysAgo
      )

      if let cachedURL = episode.cachedURL {
        let missingFileError = NSError(
          domain: NSCocoaErrorDomain,
          code: CocoaError.fileReadNoSuchFile.rawValue,
          userInfo: [
            NSUnderlyingErrorKey: NSError(
              domain: NSPOSIXErrorDomain,
              code: Int(ENOENT),
              userInfo: [NSFilePathErrorKey: cachedURL.rawValue.path]
            )
          ]
        )
        fileManager.setFileSizeError(missingFileError, for: cachedURL.rawValue)
      }

      try await cachePurger.executePurge()

      let errorLogs = sink.captured()
        .filter { $0.label == "Cache/purger" && $0.level == .error }
      #expect(errorLogs.isEmpty)
    }
  }

  @Test("executePurge handles file deletion errors gracefully")
  func executePurgeHandlesFileDeletionErrorsGracefully() async throws {
    let fourDaysAgo = Date.now.addingTimeInterval(-4 * 24 * 60 * 60)

    // Create episodes that exceed cache limit
    let episode1 = try await CacheHelpers.createCachedEpisode(
      title: "Episode 1",
      cachedFilename: "episode-1.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 1.2),
      finishDate: fourDaysAgo
    )

    let episode2 = try await CacheHelpers.createCachedEpisode(
      title: "Episode 2",
      cachedFilename: "episode-2.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 1.2),
      finishDate: fourDaysAgo
    )

    // Remove the file manually to cause a deletion error
    if let cachedURL = episode1.cachedURL {
      try fileManager.removeItem(at: cachedURL.rawValue)
    }

    // Should continue and delete episode2 despite error on episode1
    try await cachePurger.executePurge()

    // Episode 2 should be deleted even though episode 1 failed
    let updatedEpisode2 = try await repo.episode(episode2.id)
    #expect(updatedEpisode2?.cacheStatus == .uncached)
  }

  @Test("executePurge removes dangling files before purging episodes")
  func executePurgeRemovesDanglingFilesBeforePurgingEpisodes() async throws {
    // Create an episode with a cached file
    let episode = try await CacheHelpers.createCachedEpisode(
      title: "Valid Episode",
      cachedFilename: "valid-episode.mp3",
      dataSize: 10 * 1024 * 1024  // 10 MB
    )

    // Create a dangling file (file with no associated episode)
    let danglingFileURL = CacheManager.cacheDirectory.appendingPathComponent("dangling-file.mp3")
    let danglingData = Data(count: 5 * 1024 * 1024)  // 5 MB
    try await fileManager.writeData(danglingData, to: danglingFileURL)

    // Verify file exists
    #expect(fileManager.fileExists(at: danglingFileURL))

    try await cachePurger.executePurge()

    // Dangling file should be deleted
    #expect(!fileManager.fileExists(at: danglingFileURL))

    // Valid episode should still be cached (under limit)
    let updatedEpisode = try await repo.episode(episode.id)
    #expect(updatedEpisode?.cacheStatus == .cached)
  }

  @Test("executePurge handles multiple dangling files")
  func executePurgeHandlesMultipleDanglingFiles() async throws {
    // Create dangling files
    let danglingFile1URL = CacheManager.cacheDirectory.appendingPathComponent("dangling-1.mp3")
    let danglingFile2URL = CacheManager.cacheDirectory.appendingPathComponent("dangling-2.mp3")
    let danglingFile3URL = CacheManager.cacheDirectory.appendingPathComponent("dangling-3.mp3")

    let data = Data(count: 1024 * 1024)  // 1 MB each
    try await fileManager.writeData(data, to: danglingFile1URL)
    try await fileManager.writeData(data, to: danglingFile2URL)
    try await fileManager.writeData(data, to: danglingFile3URL)

    // Verify files exist
    #expect(fileManager.fileExists(at: danglingFile1URL))
    #expect(fileManager.fileExists(at: danglingFile2URL))
    #expect(fileManager.fileExists(at: danglingFile3URL))

    try await cachePurger.executePurge()

    // All dangling files should be deleted
    #expect(!fileManager.fileExists(at: danglingFile1URL))
    #expect(!fileManager.fileExists(at: danglingFile2URL))
    #expect(!fileManager.fileExists(at: danglingFile3URL))
  }

  @Test("executePurge clears cached filename when file is missing")
  func executePurgeClearsCachedFilenameWhenFileIsMissing() async throws {
    // Create an episode with a cached file
    let episode = try await CacheHelpers.createCachedEpisode(
      title: "Episode with missing file",
      cachedFilename: "missing-file.mp3",
      dataSize: 10 * 1024 * 1024  // 10 MB
    )

    // Verify episode is cached
    let cachedEpisode = try await repo.episode(episode.id)
    #expect(cachedEpisode?.cacheStatus == .cached)

    // Remove the file manually to simulate it going missing
    if let cachedURL = episode.cachedURL {
      try fileManager.removeItem(at: cachedURL.rawValue)
    }

    // Verify file no longer exists
    let cachedURL = try #require(episode.cachedURL)
    #expect(!fileManager.fileExists(at: cachedURL.rawValue))

    try await cachePurger.executePurge()

    // Episode's cached filename should be cleared
    let updatedEpisode = try await repo.episode(episode.id)
    #expect(updatedEpisode?.cacheStatus == .uncached)
    #expect(updatedEpisode?.cachedURL == nil)
  }

  @Test("executePurge uses updated user settings cache limit")
  func executePurgeUsesUpdatedUserSettingsCacheLimit() async throws {
    // Set a custom cache limit of 500 MB (0.5 GB)
    userSettings.$cacheSizeLimitGB.new(0.5)

    // Verify the cache purger uses the new limit
    let expectedLimit: Int64 = Int64(0.5 * 1024 * 1024 * 1024)  // 500 MB in bytes
    #expect(cachePurger.cacheSizeLimit == expectedLimit)

    // Create episodes that exceed the 500 MB limit
    let episode1 = try await CacheHelpers.createCachedEpisode(
      title: "Episode 1",
      cachedFilename: "episode-1.mp3",
      dataSize: Int(Double(expectedLimit) * 0.7),  // 350 MB
      finishDate: Date.now.addingTimeInterval(-2 * 24 * 60 * 60)
    )

    let episode2 = try await CacheHelpers.createCachedEpisode(
      title: "Episode 2",
      cachedFilename: "episode-2.mp3",
      dataSize: Int(Double(expectedLimit) * 0.7),  // 350 MB
      finishDate: Date.now.addingTimeInterval(-1 * 24 * 60 * 60)
    )

    // Total is ~700 MB, which exceeds 500 MB limit
    try await cachePurger.executePurge()

    // Oldest episode should be deleted to bring cache under 500 MB limit
    let updatedEpisode1 = try await repo.episode(episode1.id)
    #expect(updatedEpisode1?.cacheStatus == .uncached)

    // Newer episode should still be cached (now under 500 MB limit)
    let updatedEpisode2 = try await repo.episode(episode2.id)
    #expect(updatedEpisode2?.cacheStatus == .cached)
  }

  @Test("executePurge does not remove episodes with saveInCache set")
  func executePurgeDoesNotRemoveEpisodesWithSaveInCache() async throws {
    let fourDaysAgo = Date.now.addingTimeInterval(-4 * 24 * 60 * 60)

    // Create episodes that exceed cache limit
    let savedOldPlayed = try await CacheHelpers.createCachedEpisode(
      title: "Saved Old Played",
      cachedFilename: "saved-old-played.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.6),
      finishDate: fourDaysAgo,
      saveInCache: true
    )

    let unsavedOldPlayed = try await CacheHelpers.createCachedEpisode(
      title: "Unsaved Old Played",
      cachedFilename: "unsaved-old-played.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.6),
      finishDate: fourDaysAgo
    )

    try await cachePurger.executePurge()

    // Episode with saveInCache should still be cached
    let updatedSaved = try await repo.episode(savedOldPlayed.id)
    #expect(updatedSaved?.cacheStatus == .cached)

    // Episode without saveInCache should be deleted
    let updatedUnsaved = try await repo.episode(unsavedOldPlayed.id)
    #expect(updatedUnsaved?.cacheStatus == .uncached)
  }

  // MARK: - Helpers

  // Downloads an episode that takes the cache over its limit, returning the
  // older download's file that the purge should remove.
  private func finishDownloadOverCacheLimit() async throws -> CachedURL {
    let olderDownload = try await CacheHelpers.createCachedEpisode(
      title: "Older Download",
      cachedFilename: "older-download.mp3",
      dataSize: Int(Double(cachePurger.cacheSizeLimit) * 0.6),
      downloadDate: Date.now.addingTimeInterval(-24 * 60 * 60)
    )
    let olderCachedURL = try #require(olderDownload.cachedURL)
    stateManager.start()
    cacheManager.start()
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.unshiftToQueue(podcastEpisode.id)
    try await CacheHelpers.simulateBackgroundFinish(
      taskID,
      data: Data(count: Int(Double(cachePurger.cacheSizeLimit) * 0.6))
    )
    try await CacheHelpers.waitForCached(podcastEpisode.id)
    return olderCachedURL
  }

  private func advancePastPurgeDelay() async throws {
    try await fakeSleeper.waitForSleepRequests(for: CachePurger.purgeDelay)
    await fakeSleeper.advanceTime(by: CachePurger.purgeDelay)
  }

  private func purgeTask() throws -> UIBackgroundTaskIdentifier {
    let identifiers = application.taskIdentifiers(named: Self.purgeTaskName)
    try #require(
      identifiers.count == 1,
      "Expected one \(Self.purgeTaskName) task, got \(identifiers)"
    )
    return identifiers[0]
  }

  private func waitForEnd(of identifier: UIBackgroundTaskIdentifier) async throws {
    try await Wait.until(
      { @MainActor in !self.application.hasActiveTask(identifier: identifier) },
      { @MainActor in "Expected \(Self.purgeTaskName) background task \(identifier) to end" }
    )
    #expect(application.endCallCount(for: identifier) == 1)
  }
}
