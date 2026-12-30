// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import FactoryTesting
import Foundation
import Semaphore
import Testing

@testable import PodHaven

@Suite("of Episode finishing tests", .container, .timeLimit(.minutes(5)))
@MainActor struct EpisodeFinishingTests {
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.fakeAudioSession) private var audioSession
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.stateManager) private var stateManager
  @DynamicInjected(\.userSettings) private var userSettings

  private var avPlayer: FakeAVPlayer {
    Container.shared.avPlayer() as! FakeAVPlayer
  }

  init() async throws {
    stateManager.start()
    cacheManager.start()
    PlayHelpers.setupCommandHandling()
  }

  // MARK: - Episode Finishing

  @Test("finishing last episode with nothing queued clears state")
  func finishingLastEpisodeWithNothingQueuedClearsState() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()
    avPlayer.finishEpisode()

    try await PlayHelpers.waitFor(.stopped)
    try await PlayHelpers.waitForQueue([])
    try await PlayHelpers.waitForNoCurrentItem()
    #expect(sharedState.onDeck == nil)
    #expect(await !PlayHelpers.hasNowPlayingInfo)
  }

  @Test("finishing last episode will load next episode")
  func finishingLastEpisodeWillLoadNextEpisode() async throws {
    await playManager.start()
    let (originalEpisode, queuedEpisode) = try await Create.twoPodcastEpisodes()

    try await queue.unshift(queuedEpisode.id)
    try await playManager.load(originalEpisode)

    // Once episode is finished it will try to load the queued episode
    try await PlayHelpers.play()
    avPlayer.finishEpisode()
    try await PlayHelpers.waitForOnDeck(queuedEpisode)
    try await PlayHelpers.waitFor(.playing)
    try await PlayHelpers.waitForQueue([])
    try await PlayHelpers.waitForCurrentItem(queuedEpisode.episode.mediaURL)
  }

  @Test("advancing to next episode updates state")
  func advancingToNextEpisodeUpdatesState() async throws {
    await playManager.start()
    let (originalEpisode, queuedEpisode, incomingEpisode) =
      try await Create.threePodcastEpisodes()

    try await queue.unshift(queuedEpisode.id)
    try await queue.unshift(incomingEpisode.id)

    try await playManager.load(originalEpisode)
    try await PlayHelpers.play()
    avPlayer.finishEpisode()

    try await PlayHelpers.waitForOnDeck(incomingEpisode)
    try await PlayHelpers.waitFor(.playing)
    try await PlayHelpers.waitForQueue([queuedEpisode])
    try await PlayHelpers.waitForCurrentItem(incomingEpisode.episode.mediaURL)
  }

  @Test("advancing to mid-progress episode seeks to new time")
  func advancingToMidProgressEpisodeSeeksToNewTime() async throws {
    await playManager.start()
    let originalTime = CMTime.seconds(5)
    let queuedTime = CMTime.seconds(10)
    let (originalEpisode, queuedEpisode) = try await Create.twoPodcastEpisodes(
      Create.unsavedEpisode(currentTime: originalTime),
      Create.unsavedEpisode(currentTime: queuedTime)
    )

    try await queue.unshift(queuedEpisode.id)
    try await playManager.load(originalEpisode)
    try await PlayHelpers.play()
    try await PlayHelpers.waitFor(originalTime)

    avPlayer.finishEpisode()
    try await PlayHelpers.waitFor(queuedTime)
  }

  @Test("advancing to unplayed episode sets time to zero")
  func advancingToUnplayedEpisodeSetsTimeToZero() async throws {
    await playManager.start()
    let originalTime = CMTime.seconds(10)
    let (originalEpisode, queuedEpisode) = try await Create.twoPodcastEpisodes(
      Create.unsavedEpisode(currentTime: originalTime)
    )

    try await queue.unshift(queuedEpisode.id)
    try await playManager.load(originalEpisode)
    try await PlayHelpers.play()
    try await PlayHelpers.waitFor(originalTime)

    avPlayer.finishEpisode()
    try await PlayHelpers.waitFor(.zero)
  }

  @Test("episode is marked finished after playing to end")
  func episodeIsMarkedFinishedAfterPlayingToEnd() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()

    avPlayer.finishEpisode()
    try await PlayHelpers.waitForFinished(podcastEpisode)
  }

  @Test("replaying a finished episode to the end dates its finish from the date provider")
  func replayingFinishedEpisodeToEndRedatesItsFinish() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode(
      Create.unsavedEpisode(finishDate: 2.daysAgo)
    )
    let now = 1.hoursAgo
    Container.shared.fakeDate().freeze(at: now)

    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()
    avPlayer.finishEpisode()

    try await Wait.until(
      {
        guard let finishDate = try await repo.episode(podcastEpisode.id)?.finishDate
        else { return false }
        return finishDate.approximatelyEquals(now, accuracy: .seconds(1))
      },
      { "Expected \(podcastEpisode.toString) to be finished at the date provider's now" }
    )
  }

  @Test("episode loaded over another is marked finished after playing to end")
  func episodeLoadedOverAnotherIsMarkedFinishedAfterPlayingToEnd() async throws {
    await playManager.start()
    let (replacedEpisode, podcastEpisode) = try await Create.twoPodcastEpisodes()

    try await playManager.load(replacedEpisode)
    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()

    avPlayer.finishEpisode()
    try await PlayHelpers.waitForFinished(podcastEpisode)
  }

  @Test("finishEpisode clears onDeck and marks episode finished")
  func finishEpisodeClearsOnDeckAndMarksEpisodeFinished() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()
    try await PlayHelpers.waitForOnDeck(podcastEpisode)

    await playManager.finishEpisode(podcastEpisode.id)

    try await PlayHelpers.waitForOnDeck(nil)
    try await PlayHelpers.waitForFinished(podcastEpisode)
  }

  @Test("finishEpisode loads next episode if one exists")
  func finishEpisodeLoadsNextEpisodeIfOneExists() async throws {
    await playManager.start()
    let (currentEpisode, nextEpisode) = try await Create.twoPodcastEpisodes()

    try await queue.unshift(nextEpisode.id)
    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()

    await playManager.finishEpisode(currentEpisode.id)

    try await PlayHelpers.waitForOnDeck(nextEpisode)
    try await PlayHelpers.waitFor(.playing)
    try await PlayHelpers.waitForCurrentItem(nextEpisode.episode.mediaURL)
    try await PlayHelpers.waitForFinished(currentEpisode)
  }

  @Test("finishing playback established by an active load revokes its pending play")
  func finishingPlaybackEstablishedByActiveLoadRevokesPendingPlay() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()
    let fakeQueue = try #require(queue as? FakeQueue)
    let cleanupStarted = AsyncSemaphore(value: 0)
    let finishCleanup = AsyncSemaphore(value: 0)
    fakeQueue.beforeNextDequeueEpisode { episodeID in
      #expect(episodeID == podcastEpisode.id)
      cleanupStarted.signal()
      await finishCleanup.wait()
    }

    let pendingPlay = Task { try await playManager.play(podcastEpisode) }
    defer {
      pendingPlay.cancel()
      finishCleanup.signal()
    }
    try await cleanupStarted.waitUnlessCancelled()
    try await PlayHelpers.waitForOnDeck(podcastEpisode)

    await playManager.finishEpisode(podcastEpisode.id)

    #expect(sharedState.onDeck == nil)
    #expect(sharedState.playbackStatus == .stopped)
    finishCleanup.signal()
    _ = try await pendingPlay.valueUnlessCancelled()

    await playManager.restorePersistedEpisodeForForeground()

    #expect(sharedState.onDeck == nil)
    #expect(sharedState.currentEpisodeID == nil)
    #expect(sharedState.playbackStatus == .stopped)
    #expect(try await queue.nextEpisode == nil)
    try await PlayHelpers.waitForNoCurrentItem()
  }

  @Test("newer load during markFinished survives stale finalization")
  func newerLoadDuringMarkFinishedSurvivesStaleFinalization() async throws {
    await playManager.start()
    let (currentEpisode, selectedEpisode) = try await Create.twoPodcastEpisodes()
    let fakeRepo = try #require(repo as? FakeRepo)

    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()

    let markingStarted = AsyncSemaphore(value: 0)
    let finishMarking = AsyncSemaphore(value: 0)
    await fakeRepo.afterNextMarkFinished { episodeID in
      guard episodeID == currentEpisode.id else { return }
      markingStarted.signal()
      await finishMarking.wait()
    }

    let finalization = Task { await playManager.finishEpisode(currentEpisode.id) }
    defer {
      finalization.cancel()
      finishMarking.signal()
    }
    try await markingStarted.waitUnlessCancelled()

    try await playManager.load(selectedEpisode)
    try await PlayHelpers.waitForOnDeck(selectedEpisode)
    try await PlayHelpers.waitForCurrentItem(selectedEpisode.episode.mediaURL)

    finishMarking.signal()
    try await finalization.valueUnlessCancelled()

    try await PlayHelpers.waitForOnDeck(selectedEpisode)
    try await PlayHelpers.waitForCurrentItem(selectedEpisode.episode.mediaURL)
    #expect(try await queue.nextEpisode == nil)
  }

  @Test("finalization yields to a newer load already in preflight")
  func finalizationYieldsToNewerLoadAlreadyInPreflight() async throws {
    await playManager.start()
    let (currentEpisode, selectedEpisode) = try await Create.twoPodcastEpisodes()

    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()

    PlayHelpers.failAudioSessionConfiguration()

    let selectedPlay = Task { try await playManager.play(selectedEpisode) }
    defer { selectedPlay.cancel() }
    try await PlayHelpers.waitForFailedAudioSessionConfigurationAttempt()
    try await PlayHelpers.waitForOnDeck(currentEpisode)

    await playManager.finishEpisode(currentEpisode.id)
    try await PlayHelpers.recoverAudioSessionConfiguration()
    _ = try await selectedPlay.valueUnlessCancelled()

    try await PlayHelpers.waitForOnDeck(selectedEpisode)
    try await PlayHelpers.waitForCurrentItem(selectedEpisode.episode.mediaURL)
    try await PlayHelpers.waitFor(.playing)
    #expect(try await queue.nextEpisode == nil)
  }

  @Test("failed newer preflight clears finished outgoing episode")
  func failedNewerPreflightClearsFinishedOutgoingEpisode() async throws {
    await playManager.start()
    let (currentEpisode, selectedEpisode) = try await Create.twoPodcastEpisodes()

    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()

    PlayHelpers.failAudioSessionConfiguration()

    let selectedPlay = Task { try await playManager.play(selectedEpisode) }
    defer { selectedPlay.cancel() }
    try await PlayHelpers.waitForFailedAudioSessionConfigurationAttempt()

    await playManager.finishEpisode(currentEpisode.id)
    try await PlayHelpers.advanceAudioSessionRetryBackoff()
    _ = try await selectedPlay.valueUnlessCancelled()

    #expect(sharedState.onDeck == nil)
    #expect(sharedState.currentEpisodeID == nil)
    #expect(sharedState.playbackStatus == .stopped)
    #expect(try await queue.nextEpisode == nil)
  }

  @Test("finalization during outgoing restoration leaves finished episode out of queue")
  func finalizationDuringOutgoingRestorationLeavesFinishedEpisodeOutOfQueue() async throws {
    await playManager.start()
    let (currentEpisode, selectedEpisode) = try await Create.twoPodcastEpisodes()
    let fakeQueue = try #require(queue as? FakeQueue)

    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()

    let restorationStarted = AsyncSemaphore(value: 0)
    let finishRestoration = AsyncSemaphore(value: 0)
    fakeQueue.beforeUnshiftEpisode { episodeID in
      guard episodeID == currentEpisode.id else { return }
      restorationStarted.signal()
      await finishRestoration.wait()
    }

    let selectedPlay = Task { try await playManager.play(selectedEpisode) }
    defer {
      selectedPlay.cancel()
      finishRestoration.signal()
    }
    try await restorationStarted.waitUnlessCancelled()
    #expect(sharedState.onDeck == nil)

    await playManager.finishEpisode(currentEpisode.id)
    finishRestoration.signal()
    _ = try await selectedPlay.valueUnlessCancelled()

    try await PlayHelpers.waitForOnDeck(selectedEpisode)
    try await PlayHelpers.waitForCurrentItem(selectedEpisode.episode.mediaURL)
    try await PlayHelpers.waitFor(.playing)
    #expect(try await queue.nextEpisode == nil)
  }

  @Test("stale finalization after a newer load removes the finished outgoing episode")
  func staleFinalizationAfterNewerLoadRemovesFinishedOutgoingEpisode() async throws {
    await playManager.start()
    let (currentEpisode, selectedEpisode) = try await Create.twoPodcastEpisodes()

    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()
    try await playManager.play(selectedEpisode)
    #expect(try await queue.nextEpisode?.id == currentEpisode.id)

    await playManager.finishEpisode(currentEpisode.id)

    try await PlayHelpers.waitForOnDeck(selectedEpisode)
    try await PlayHelpers.waitForCurrentItem(selectedEpisode.episode.mediaURL)
    try await PlayHelpers.waitFor(.playing)
    #expect(try await queue.nextEpisode == nil)
  }

  @Test("newer load during next episode resolution survives stale finalization")
  func newerLoadDuringNextEpisodeResolutionSurvivesStaleFinalization() async throws {
    await playManager.start()
    let (currentEpisode, queuedEpisode, selectedEpisode) =
      try await Create.threePodcastEpisodes()
    let fakeQueue = try #require(queue as? FakeQueue)

    try await queue.unshift(queuedEpisode.id)
    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()

    let resolutionStarted = AsyncSemaphore(value: 0)
    let finishResolution = AsyncSemaphore(value: 0)
    fakeQueue.beforeNextEpisode {
      resolutionStarted.signal()
      await finishResolution.wait()
    }

    let finalization = Task { await playManager.finishEpisode(currentEpisode.id) }
    defer {
      finalization.cancel()
      finishResolution.signal()
    }
    try await resolutionStarted.waitUnlessCancelled()
    #expect(sharedState.onDeck == nil)

    try await playManager.load(selectedEpisode)
    try await PlayHelpers.waitForOnDeck(selectedEpisode)
    try await PlayHelpers.waitForCurrentItem(selectedEpisode.episode.mediaURL)

    finishResolution.signal()
    try await finalization.valueUnlessCancelled()

    try await PlayHelpers.waitForOnDeck(selectedEpisode)
    try await PlayHelpers.waitForCurrentItem(selectedEpisode.episode.mediaURL)
  }

  @Test("newer play during automatic load cleanup survives stale autoplay")
  func newerPlayDuringAutomaticLoadCleanupSurvivesStaleAutoplay() async throws {
    await playManager.start()
    let (currentEpisode, automaticEpisode, selectedEpisode) =
      try await Create.threePodcastEpisodes()
    let fakeQueue = try #require(queue as? FakeQueue)

    try await queue.unshift(automaticEpisode.id)
    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()

    let automaticCleanupStarted = AsyncSemaphore(value: 0)
    let finishAutomaticCleanup = AsyncSemaphore(value: 0)
    fakeQueue.beforeNextDequeueEpisode { episodeID in
      #expect(episodeID == automaticEpisode.id)
      automaticCleanupStarted.signal()
      await finishAutomaticCleanup.wait()
    }

    let finalization = Task { await playManager.finishEpisode(currentEpisode.id) }
    defer {
      finalization.cancel()
      finishAutomaticCleanup.signal()
    }
    try await automaticCleanupStarted.waitUnlessCancelled()
    try await PlayHelpers.waitForOnDeck(automaticEpisode)

    PlayHelpers.failAudioSessionConfiguration()

    let selectedPlay = Task { try await playManager.play(selectedEpisode) }
    defer { selectedPlay.cancel() }
    try await PlayHelpers.waitForFailedAudioSessionConfigurationAttempt()

    finishAutomaticCleanup.signal()
    try await finalization.valueUnlessCancelled()
    try await PlayHelpers.recoverAudioSessionConfiguration()
    _ = try await selectedPlay.valueUnlessCancelled()

    try await PlayHelpers.waitForOnDeck(selectedEpisode)
    try await PlayHelpers.waitForCurrentItem(selectedEpisode.episode.mediaURL)
    try await PlayHelpers.waitFor(.playing)
  }

  @Test("retryable newer play remains pending after stale automatic load settles")
  func retryableNewerPlayRemainsPendingAfterStaleAutomaticLoadSettles() async throws {
    await playManager.start()
    let (currentEpisode, automaticEpisode, selectedEpisode) =
      try await Create.threePodcastEpisodes()
    let fakeQueue = try #require(queue as? FakeQueue)

    try await queue.unshift(automaticEpisode.id)
    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()

    let automaticCleanupStarted = AsyncSemaphore(value: 0)
    let finishAutomaticCleanup = AsyncSemaphore(value: 0)
    fakeQueue.beforeNextDequeueEpisode { episodeID in
      #expect(episodeID == automaticEpisode.id)
      automaticCleanupStarted.signal()
      await finishAutomaticCleanup.wait()
    }

    let finalization = Task { await playManager.finishEpisode(currentEpisode.id) }
    defer {
      finalization.cancel()
      finishAutomaticCleanup.signal()
    }
    try await automaticCleanupStarted.waitUnlessCancelled()
    try await PlayHelpers.waitForOnDeck(automaticEpisode)

    try await PlayHelpers.failingAudioSessionConfiguration {
      try await playManager.play(selectedEpisode)
    }

    finishAutomaticCleanup.signal()
    try await finalization.valueUnlessCancelled()
    await playManager.restorePersistedEpisodeForForeground()

    try #require(sharedState.onDeck?.id == selectedEpisode.id)
    try await PlayHelpers.waitForCurrentItem(selectedEpisode.episode.mediaURL)
    try await PlayHelpers.waitFor(.playing)
  }

  @Test("next episode preflight failure stops playback and preserves the queue")
  func nextEpisodePreflightFailureStopsPlaybackAndPreservesQueue() async throws {
    await playManager.start()
    let (currentEpisode, nextEpisode) = try await Create.twoPodcastEpisodes()

    try await queue.unshift(nextEpisode.id)
    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()
    try await PlayHelpers.waitForAudioActive(true)

    try await PlayHelpers.failingAudioSessionConfiguration {
      await playManager.finishEpisode(currentEpisode.id)
    }

    try await PlayHelpers.waitFor(.stopped)
    try await PlayHelpers.waitForAudioActive(false)
    try await PlayHelpers.waitForOnDeck(nil)
    try await PlayHelpers.waitForNoCurrentItem()
    try await PlayHelpers.waitForQueue([nextEpisode])
  }

  @Test("next episode activation error stops playback and preserves the queue")
  func nextEpisodeActivationErrorStopsPlaybackAndPreservesQueue() async throws {
    await playManager.start()
    let (currentEpisode, nextEpisode) = try await Create.twoPodcastEpisodes()

    try await queue.unshift(nextEpisode.id)
    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()
    try await PlayHelpers.waitForAudioActive(true)

    audioSession.activationError { $0 = TestError.simulatedFailure }
    await playManager.finishEpisode(currentEpisode.id)

    try await PlayHelpers.waitFor(.stopped)
    try await PlayHelpers.waitForAudioActive(false)
    try await PlayHelpers.waitForOnDeck(nil)
    try await PlayHelpers.waitForNoCurrentItem()
    try await PlayHelpers.waitForQueue([nextEpisode])
  }

  @Test("finishEpisode stops playback if no next episode exists")
  func finishEpisodeStopsPlaybackIfNoNextEpisodeExists() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()
    try await PlayHelpers.waitFor(.playing)

    await playManager.finishEpisode(podcastEpisode.id)

    try await PlayHelpers.waitFor(.stopped)
    try await PlayHelpers.waitForOnDeck(nil)
    try await PlayHelpers.waitForFinished(podcastEpisode)
  }

  @Test("stopping playback tells interrupted apps they can resume")
  func stoppingPlaybackTellsInterruptedAppsTheyCanResume() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()
    avPlayer.finishEpisode()

    try await PlayHelpers.waitFor(.stopped)
    try await Wait.until(
      {
        let deactivations = await audioSession.deactivationOptions
        return !deactivations.isEmpty
          && deactivations.allSatisfy { $0.contains(.notifyOthersOnDeactivation) }
      },
      { await "Deactivation options: \(audioSession.deactivationOptions.map(\.rawValue))" }
    )
  }

  // MARK: - Stop After Current Episode

  @Test("stopAfterCurrentEpisode stops at episode end instead of advancing to queued episode")
  func stopAfterCurrentEpisodeStopsInsteadOfAdvancing() async throws {
    await playManager.start()
    let (currentEpisode, queuedEpisode) = try await Create.twoPodcastEpisodes()

    try await queue.unshift(queuedEpisode.id)
    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()

    sharedState.setStopAfterCurrentEpisode(true)
    avPlayer.finishEpisode()

    try await PlayHelpers.waitFor(.stopped)
    try await PlayHelpers.waitForOnDeck(nil)
    try await PlayHelpers.waitForFinished(currentEpisode)
    try await PlayHelpers.waitForQueue([queuedEpisode])
    #expect(sharedState.stopAfterCurrentEpisode == false)
  }

  @Test("stopAfterCurrentEpisode stops instead of auto-playing top recommendation")
  func stopAfterCurrentEpisodeStopsInsteadOfRecommendation() async throws {
    await playManager.start()
    userSettings.$autoPlayTopRecommendationWhenQueueEmpty.new(true)
    let (currentEpisode, recommendedEpisode) = try await Create.twoPodcastEpisodes()

    sharedState.setRecommendedEpisodePool([recommendedEpisode.id])

    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()

    sharedState.setStopAfterCurrentEpisode(true)
    await playManager.finishEpisode(currentEpisode.id)

    try await PlayHelpers.waitFor(.stopped)
    try await PlayHelpers.waitForOnDeck(nil)
    try await PlayHelpers.waitForFinished(currentEpisode)
    #expect(sharedState.stopAfterCurrentEpisode == false)
  }

  @Test("manually starting a different episode clears stopAfterCurrentEpisode")
  func startingDifferentEpisodeClearsStopAfterCurrentEpisode() async throws {
    await playManager.start()
    let (currentEpisode, otherEpisode) = try await Create.twoPodcastEpisodes()

    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()

    sharedState.setStopAfterCurrentEpisode(true)
    try await playManager.load(otherEpisode)

    try await PlayHelpers.waitForOnDeck(otherEpisode)
    #expect(sharedState.stopAfterCurrentEpisode == false)
  }

  // MARK: - Auto-play Top Recommendation

  @Test(
    """
    finishEpisode auto-plays top recommendation when queue is empty and \
    autoPlayTopRecommendationWhenQueueEmpty is enabled
    """
  )
  func finishEpisodeAutoPlaysTopRecommendationWhenEnabled() async throws {
    await playManager.start()
    userSettings.$autoPlayTopRecommendationWhenQueueEmpty.new(true)
    let (currentEpisode, recommendedEpisode) = try await Create.twoPodcastEpisodes()

    sharedState.setRecommendedEpisodePool([recommendedEpisode.id])

    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()

    await playManager.finishEpisode(currentEpisode.id)

    try await PlayHelpers.waitForOnDeck(recommendedEpisode)
    try await PlayHelpers.waitFor(.playing)
    try await PlayHelpers.waitForCurrentItem(recommendedEpisode.episode.mediaURL)
    try await PlayHelpers.waitForFinished(currentEpisode)
  }

  @Test(
    """
    finishEpisode stops when autoPlayTopRecommendationWhenQueueEmpty is disabled, \
    even if recommendations are available
    """
  )
  func finishEpisodeStopsWhenAutoPlayDisabled() async throws {
    await playManager.start()
    userSettings.$autoPlayTopRecommendationWhenQueueEmpty.new(false)
    let (currentEpisode, recommendedEpisode) = try await Create.twoPodcastEpisodes()

    sharedState.setRecommendedEpisodePool([recommendedEpisode.id])

    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()

    await playManager.finishEpisode(currentEpisode.id)

    try await PlayHelpers.waitFor(.stopped)
    try await PlayHelpers.waitForOnDeck(nil)
    try await PlayHelpers.waitForFinished(currentEpisode)
  }

  @Test("finishEpisode stops when auto-play is enabled but no recommendations are published")
  func finishEpisodeStopsWhenNoRecommendationsAvailable() async throws {
    await playManager.start()
    userSettings.$autoPlayTopRecommendationWhenQueueEmpty.new(true)
    let podcastEpisode = try await Create.podcastEpisode()

    sharedState.setRecommendedEpisodePool([])

    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()

    await playManager.finishEpisode(podcastEpisode.id)

    try await PlayHelpers.waitFor(.stopped)
    try await PlayHelpers.waitForOnDeck(nil)
    try await PlayHelpers.waitForFinished(podcastEpisode)
  }

  @Test("finishEpisode prefers queued episode over top recommendation")
  func finishEpisodeQueueTakesPrecedenceOverRecommendation() async throws {
    await playManager.start()
    userSettings.$autoPlayTopRecommendationWhenQueueEmpty.new(true)
    let (currentEpisode, queuedEpisode, recommendedEpisode) =
      try await Create.threePodcastEpisodes()

    try await queue.unshift(queuedEpisode.id)
    sharedState.setRecommendedEpisodePool([recommendedEpisode.id])

    try await playManager.load(currentEpisode)
    try await PlayHelpers.play()

    await playManager.finishEpisode(currentEpisode.id)

    try await PlayHelpers.waitForOnDeck(queuedEpisode)
    try await PlayHelpers.waitFor(.playing)
    try await PlayHelpers.waitForCurrentItem(queuedEpisode.episode.mediaURL)
  }

  // Pins the cold-launch behavior: finishing the last episode with empty
  // queue and autoplay disabled clears `currentEpisodeID`, so a later cold
  // launch won't try to resume the finished episode.
  @Test("finishEpisode with no replacement nils currentEpisodeID")
  func finishEpisodeNoReplacementNilsCurrentEpisodeID() async throws {
    await playManager.start()
    userSettings.$autoPlayTopRecommendationWhenQueueEmpty.new(false)
    let podcastEpisode = try await Create.podcastEpisode()

    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()
    #expect(sharedState.currentEpisodeID == podcastEpisode.id)

    await playManager.finishEpisode(podcastEpisode.id)

    try await PlayHelpers.waitFor(.stopped)
    try await PlayHelpers.waitForOnDeck(nil)
    #expect(sharedState.currentEpisodeID == nil)
  }

  // MARK: - Finishing During Recovery

  enum Recovery: CaseIterable {
    case failedRestoreReload, mediaServicesResetReload, itemFailure
  }

  private func suspendRecoveryLookup(
    _ recovery: Recovery
  ) async throws -> (episode: PodcastEpisode, recovering: Task<Void, Never>) {
    let fakeRepo = try #require(repo as? FakeRepo)
    let duration = CMTime.seconds(240)
    let currentTime = CMTime.seconds(100)
    let podcastEpisode: PodcastEpisode
    switch recovery {
    case .failedRestoreReload:
      podcastEpisode = try await PlayHelpers.awaitOnDeckRecoveryReload(
        .failedRestore,
        duration: duration,
        currentTime: currentTime
      )
    case .mediaServicesResetReload:
      podcastEpisode = try await PlayHelpers.awaitOnDeckRecoveryReload(
        .mediaServicesReset,
        duration: duration,
        currentTime: currentTime
      )
    case .itemFailure:
      await playManager.start()
      podcastEpisode = try await Create.podcastEpisode()
      try await playManager.play(podcastEpisode)
    }

    fakeRepo.podcastEpisodeFetchHold.holdNext()
    let recovering = Task {
      guard recovery != .itemFailure else { return await playManager.handlePlaybackFailure() }
      await playManager.play()?.value
    }
    try await fakeRepo.podcastEpisodeFetchHold.awaitParked()
    return (podcastEpisode, recovering)
  }

  @Test(
    "finishing an episode while its recovery looks it up plays the next episode",
    arguments: Recovery.allCases
  )
  func finishDuringRecoveryLookupAdvances(recovery: Recovery) async throws {
    let (finishedEpisode, recovering) = try await suspendRecoveryLookup(recovery)
    let nextEpisode = try await Create.podcastEpisode()
    try await queue.unshift(nextEpisode.id)

    let resolving = AsyncLatch<Void>()
    let resolved = AsyncLatch<Void>()
    try #require(queue as? FakeQueue)
      .beforeNextEpisode {
        resolving.open()
        try await resolved.wait()
      }
    let finishing = Task { await playManager.finishEpisode() }
    try await resolving.wait()
    try #require(repo as? FakeRepo).podcastEpisodeFetchHold.release()
    try await recovering.valueUnlessCancelled()
    resolved.open()
    try await finishing.valueUnlessCancelled()

    try #require(sharedState.onDeck?.id == nextEpisode.id)
    try await PlayHelpers.awaitStatus(.playing)
    #expect(await playManager.settledOnDeckID == nextEpisode.id)
    #expect(try await PlayHelpers.queuedEpisodeIDs.isEmpty)
    #expect(try await repo.podcastEpisode(finishedEpisode.id)?.episode.finishDate != nil)
    #expect(Container.shared.alert().config?.title != "Error")
  }

  @Test(
    "finishing the last episode while its recovery looks it up doesn't bring it back",
    arguments: Recovery.allCases
  )
  func finishLastEpisodeDuringRecoveryLookupStops(recovery: Recovery) async throws {
    let (finishedEpisode, recovering) = try await suspendRecoveryLookup(recovery)

    await playManager.finishEpisode()
    try #require(repo as? FakeRepo).podcastEpisodeFetchHold.release()
    try await recovering.valueUnlessCancelled()

    #expect(sharedState.onDeck == nil)
    #expect(sharedState.currentEpisodeID == nil)
    #expect(sharedState.playbackStatus == .stopped)
    #expect(try await PlayHelpers.queuedEpisodeIDs.isEmpty)
    #expect(try await repo.podcastEpisode(finishedEpisode.id)?.episode.finishDate != nil)
  }

  @Test("an episode that ends with nothing to follow leaves a Siri request resolving")
  func endWithNothingToFollowKeepsResolvingRequest() async throws {
    let (endingEpisode, requestedEpisode) = try await Create.twoPodcastEpisodes()
    let fakeRepo = try #require(repo as? FakeRepo)
    await Container.shared.appLauncher().prepareForPlayback()
    try await playManager.play(endingEpisode)

    fakeRepo.podcastEpisodeFetchHold.holdNext()
    async let request = Container.shared.siriPlayback().play(.episode(requestedEpisode.id))
    try await fakeRepo.podcastEpisodeFetchHold.awaitParked()
    avPlayer.finishEpisode()
    try await PlayHelpers.awaitStatus(.stopped)
    #expect(sharedState.onDeck == nil)
    fakeRepo.podcastEpisodeFetchHold.release()

    #expect(await request == .played)
    #expect(sharedState.onDeck?.id == requestedEpisode.id)
  }
}
