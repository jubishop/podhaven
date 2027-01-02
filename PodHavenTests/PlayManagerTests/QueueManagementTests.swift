// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Semaphore
import Testing

@testable import PodHaven

@Suite("of Queue management tests", .container, .timeLimit(.minutes(5)))
@MainActor struct QueueManagementTests {
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.fakeEpisodeAssetLoader) private var episodeAssetLoader
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.stateManager) private var stateManager

  private var avPlayer: FakeAVPlayer {
    Container.shared.fakeAVPlayer()
  }

  init() async throws {
    stateManager.start()
    cacheManager.start()
    PlayHelpers.setupCommandHandling()
  }

  // MARK: - Queue Management

  @Test("loading an episode removes it from the queue")
  func loadingAnEpisodeRemovesItFromQueue() async throws {
    await playManager.start()
    let (playingEpisode, queuedEpisode) = try await Create.twoPodcastEpisodes()

    try await queue.unshift(queuedEpisode.id)
    try await queue.unshift(playingEpisode.id)
    try await PlayHelpers.waitForQueue([playingEpisode, queuedEpisode])

    try await playManager.load(playingEpisode)

    try await PlayHelpers.waitForQueue([queuedEpisode])
    try await PlayHelpers.waitForCurrentItem(playingEpisode.episode.mediaURL)
    try await PlayHelpers.waitForOnDeck(playingEpisode)
  }

  @Test("loading a new episode puts current episode back in queue")
  func loadingAnEpisodePutsCurrentEpisodeBackInQueue() async throws {
    await playManager.start()
    let (playingEpisode, incomingEpisode) = try await Create.twoPodcastEpisodes()

    try await playManager.load(playingEpisode)
    try await playManager.load(incomingEpisode)

    try await PlayHelpers.waitForQueue([playingEpisode])
    try await PlayHelpers.waitForCurrentItem(incomingEpisode.episode.mediaURL)
    try await PlayHelpers.waitForOnDeck(incomingEpisode)
  }

  @Test("loading failure unshifts onto queue")
  func loadingFailureUnshiftsOntoQueue() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    await episodeAssetLoader.respond(
      to: podcastEpisode.episode.mediaURL,
      error: TestError.assetLoadFailure(podcastEpisode)
    )
    await #expect(throws: (any Error).self) {
      try await playManager.load(podcastEpisode)
    }

    try await PlayHelpers.waitFor(.stopped)
    try await PlayHelpers.waitForQueue([podcastEpisode])
    try await PlayHelpers.waitForNoCurrentItem()
  }

  @Test("loading failure with existing episode unshifts both onto queue")
  func loadingFailureWithExistingEpisodeUnshiftsBothOntoQueue() async throws {
    await playManager.start()
    let (playingEpisode, episodeToLoad) = try await Create.twoPodcastEpisodes()

    try await playManager.load(playingEpisode)
    await episodeAssetLoader.respond(
      to: episodeToLoad.episode.mediaURL,
      error: TestError.assetLoadFailure(playingEpisode)
    )
    await #expect(throws: (any Error).self) {
      try await playManager.load(episodeToLoad)
    }

    try await PlayHelpers.waitFor(.stopped)
    try await PlayHelpers.waitForQueue([episodeToLoad, playingEpisode])
    try await PlayHelpers.waitForNoCurrentItem()
  }

  @Test("superseding a blocked outgoing restore preserves the prior episode")
  func supersedingBlockedOutgoingRestorePreservesPriorEpisode() async throws {
    await playManager.start()
    let (playingEpisode, interruptedEpisode, replacementEpisode) =
      try await Create.threePodcastEpisodes()
    let fakeQueue = try #require(queue as? FakeQueue)

    try await playManager.load(playingEpisode)
    let restoreStarted = AsyncSemaphore(value: 0)
    let finishRestore = AsyncSemaphore(value: 0)
    fakeQueue.beforeUnshiftEpisode { episodeID in
      guard episodeID == playingEpisode.id else { return }
      restoreStarted.signal()
      await finishRestore.wait()
      try Task.checkCancellation()
    }

    let interruptedLoad = Task { try await playManager.load(interruptedEpisode) }
    defer {
      interruptedLoad.cancel()
      finishRestore.signal()
    }
    try await restoreStarted.waitUnlessCancelled()

    let replacementRelease = await episodeAssetLoader.waitRespond(
      to: replacementEpisode.episode.mediaURL,
      data: (true, .seconds(60))
    )
    let replacementLoad = Task { try await playManager.load(replacementEpisode) }
    defer {
      replacementLoad.cancel()
      replacementRelease.signal()
    }
    try await PlayHelpers.waitFor(.loading(replacementEpisode.episode.title))

    finishRestore.signal()
    await #expect(throws: (any Error).self) {
      try await interruptedLoad.value
    }
    replacementRelease.signal()
    #expect(try await replacementLoad.valueUnlessCancelled() == true)

    try await PlayHelpers.waitForOnDeck(replacementEpisode)
    try await PlayHelpers.waitForQueue([interruptedEpisode, playingEpisode])
  }

  @Test("loading same episode during load does not unshift onto queue")
  func loadingSameEpisodeDuringLoadDoesNotUnshiftOntoQueue() async throws {
    await playManager.start()
    let originalEpisode = try await Create.podcastEpisode()

    try await PlayHelpers.executeMidLoad(for: originalEpisode.episode.mediaURL) {
      await episodeAssetLoader.clearCustomHandler(for: originalEpisode.episode)
      try await playManager.load(originalEpisode)
    }
    await #expect(throws: (any Error).self) {
      try await playManager.load(originalEpisode)
    }

    try await PlayHelpers.waitForQueue([])
    try await PlayHelpers.waitForCurrentItem(originalEpisode.episode.mediaURL)
    try await PlayHelpers.waitForOnDeck(originalEpisode)
  }

  @Test("loading same episode during image fetching does not unshift onto queue")
  func loadingSameEpisodeDuringImageFetchingDoesNotUnshiftOntoQueue() async throws {
    await playManager.start()
    let originalEpisode = try await Create.podcastEpisode()

    try await PlayHelpers.executeMidImageFetch(for: originalEpisode.image) {
      Container.shared.fakeDataLoader().clearCustomHandler(for: originalEpisode.image)
      try await playManager.load(originalEpisode)
    }
    try await playManager.load(originalEpisode)

    try await PlayHelpers.waitForQueue([])
    try await PlayHelpers.waitForCurrentItem(originalEpisode.episode.mediaURL)
    try await PlayHelpers.waitForOnDeck(originalEpisode)
  }

  // The previously-OnDeck ("outgoing") episode must remain visible somewhere
  // in the queue for the entire duration of a load attempt. Before the fix,
  // performLoad cleared OnDeck and only restored the outgoing episode to the
  // queue inside cleanUpAfterLoad{Success,Failure}, which left a window —
  // equal to the full load duration, ~12s of timeout in the field — where
  // the user's previously-playing episode existed neither as OnDeck nor in
  // the queue.
  @Test("outgoing episode stays at top of queue throughout a successful load")
  func outgoingStaysAtTopOfQueueThroughoutSuccessfulLoad() async throws {
    await playManager.start()
    let (playingEpisode, incomingEpisode) = try await Create.twoPodcastEpisodes()

    try await playManager.load(playingEpisode)
    try await PlayHelpers.waitForOnDeck(playingEpisode)
    try await PlayHelpers.waitForQueue([])

    let loadingSemaphore = await episodeAssetLoader.waitRespond(
      to: incomingEpisode.episode.mediaURL,
      data: (true, .seconds(60))
    )

    let loadTask = Task { try await playManager.load(incomingEpisode) }
    try await PlayHelpers.waitFor(.loading(incomingEpisode.episode.title))

    do {
      try await PlayHelpers.waitForQueue([playingEpisode])
    } catch {
      loadingSemaphore.signal()
      do {
        _ = try await loadTask.valueUnlessCancelled()
      } catch {
        Issue.record(error)
      }
      throw error
    }

    loadingSemaphore.signal()
    _ = try await loadTask.valueUnlessCancelled()

    try await PlayHelpers.waitForOnDeck(incomingEpisode)
    try await PlayHelpers.waitForQueue([playingEpisode])
  }

  @Test("outgoing episode stays at top of queue throughout a failed load")
  func outgoingStaysAtTopOfQueueThroughoutFailedLoad() async throws {
    await playManager.start()
    let (playingEpisode, episodeToLoad) = try await Create.twoPodcastEpisodes()

    try await playManager.load(playingEpisode)
    try await PlayHelpers.waitForOnDeck(playingEpisode)
    try await PlayHelpers.waitForQueue([])

    let failureSemaphore = await episodeAssetLoader.waitRespond(
      to: episodeToLoad.episode.mediaURL,
      error: TestError.assetLoadFailure(episodeToLoad)
    )

    let loadTask = Task { try await playManager.load(episodeToLoad) }
    try await PlayHelpers.waitFor(.loading(episodeToLoad.episode.title))

    do {
      try await PlayHelpers.waitForQueue([playingEpisode])
    } catch {
      failureSemaphore.signal()
      await #expect(throws: (any Error).self) { try await loadTask.valueUnlessCancelled() }
      throw error
    }

    failureSemaphore.signal()
    await #expect(throws: (any Error).self) { try await loadTask.value }

    try await PlayHelpers.waitFor(.stopped)
    try await PlayHelpers.waitForQueue([episodeToLoad, playingEpisode])
  }

  @Test("failed episode is reloaded once, then unshifted back to queue")
  func failedEpisodeGetsUnshiftedBackToQueue() async throws {
    Container.shared.fakeContinuousClock().freeze()
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await playManager.load(podcastEpisode)
    try await PlayHelpers.waitForCurrentItem(podcastEpisode.episode.mediaURL)
    try await PlayHelpers.waitForOnDeck(podcastEpisode)

    let failedItem = try #require(avPlayer.current as? FakeAVPlayerItem)
    failedItem.setStatus(.failed)
    let reloadedItem: FakeAVPlayerItem = try await Wait.forValue { @MainActor in
      guard let item = avPlayer.current as? FakeAVPlayerItem, item !== failedItem,
        sharedState.playbackStatus == .paused
      else { return nil }
      return item
    }
    try await PlayHelpers.waitForOnDeck(podcastEpisode)

    // A second failure inside the recovery window returns the episode to the queue
    reloadedItem.setStatus(.failed)
    try await PlayHelpers.waitForNoCurrentItem()
    try await PlayHelpers.waitForQueue([podcastEpisode])
    try await PlayHelpers.waitForOnDeck(nil)
    try await PlayHelpers.waitFor(.stopped)
  }
}
