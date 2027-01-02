// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Semaphore
import Testing

@testable import PodHaven

@Suite("of Player event ownership tests", .container, .timeLimit(.minutes(5)))
@MainActor struct PlayerEventOwnershipTests {
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.fakeEpisodeAssetLoader) private var episodeAssetLoader
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.stateManager) private var stateManager

  private var avPlayer: FakeAVPlayer {
    guard let avPlayer = Container.shared.avPlayer() as? FakeAVPlayer else {
      Assert.fatal("Expected FakeAVPlayer")
    }
    return avPlayer
  }

  init() {
    stateManager.start()
    cacheManager.start()
  }

  @Test("buffered retired failure is ignored before current failure")
  func bufferedRetiredFailureIgnoredBeforeCurrentFailure() async throws {
    let (retiredEpisode, replacementEpisode) = try await Create.twoPodcastEpisodes()
    let fakeQueue = try #require(queue as? FakeQueue)

    try await playManager.load(retiredEpisode)
    let retiredItem = try #require(avPlayer.current as? FakeAVPlayerItem)
    retiredItem.setStatus(.failed)

    try await playManager.load(replacementEpisode)
    let replacementItem = try #require(avPlayer.current as? FakeAVPlayerItem)
    await episodeAssetLoader.respond(
      to: replacementEpisode.episode.mediaURL,
      error: TestError.simulatedFailure
    )
    let firstFailedEpisodeID = ThreadSafe<Episode.ID?>(nil)
    let failureHandled = AsyncSemaphore(value: 0)
    let replacementQueued = AsyncSemaphore(value: 0)
    let queueStream = sharedState.$queuedPodcastEpisodes.stream()
    let queueObservationTask = Task {
      for await episodes in queueStream
      where episodes.contains(where: {
        $0.id == replacementEpisode.id
      }) {
        replacementQueued.signal()
        return
      }
    }
    defer { queueObservationTask.cancel() }

    fakeQueue.beforeUnshiftEpisode { episodeID in
      firstFailedEpisodeID(episodeID)
      failureHandled.signal()
    }
    replacementItem.setStatus(.failed)

    playManager.startStreamConsumers()
    try await failureHandled.waitUnlessCancelled()

    try #require(firstFailedEpisodeID() == replacementEpisode.id)
    try await replacementQueued.waitUnlessCancelled()
    #expect(sharedState.onDeck == nil)
  }

  @Test("buffered current time from retired episode cannot update replacement")
  func bufferedCurrentTimeCannotUpdateReplacement() async throws {
    let (retiredEpisode, replacementEpisode) = try await Create.twoPodcastEpisodes()

    try await playManager.load(retiredEpisode)
    let podAVPlayer = Container.shared.podAVPlayer()
    avPlayer.seekHandler = { _ in false }
    await podAVPlayer.seek(to: .seconds(30))

    try await playManager.load(replacementEpisode)
    let replacementTimeApplied = AsyncSemaphore(value: 0)
    let onDeckStream = sharedState.$onDeck.stream()
    let observationTask = Task {
      for await onDeck in onDeckStream where onDeck?.id == replacementEpisode.id {
        guard onDeck?.currentTime == .seconds(5) else { continue }
        replacementTimeApplied.signal()
        return
      }
    }
    defer { observationTask.cancel() }

    playManager.startStreamConsumers()
    await podAVPlayer.seek(to: .seconds(5))
    try await replacementTimeApplied.waitUnlessCancelled()

    #expect(sharedState.onDeck?.id == replacementEpisode.id)
    #expect(sharedState.onDeck?.maxPlaybackTime == .seconds(5))
  }

  @Test("retired control status cannot alter replacement playback state")
  func retiredControlStatusCannotAlterReplacementState() async throws {
    let (retiredEpisode, replacementEpisode) = try await Create.twoPodcastEpisodes()

    try await playManager.load(retiredEpisode)
    let retiredObservation = try #require(avPlayer.statusObservations.last)
    try await playManager.load(replacementEpisode)
    retiredObservation.handler(.playing, nil)

    let observedStatuses = ThreadSafe<[PlaybackStatus]>([])
    let waitingObserved = AsyncSemaphore(value: 0)
    let statusStream = sharedState.$playbackStatus.stream()
    let observationTask = Task {
      for await status in statusStream {
        observedStatuses { $0.append(status) }
        if status == .waiting {
          waitingObserved.signal()
          return
        }
      }
    }
    defer { observationTask.cancel() }

    playManager.startStreamConsumers()
    avPlayer.waitingToPlay()
    try await waitingObserved.waitUnlessCancelled()

    #expect(observedStatuses().contains(.playing) == false)
    #expect(sharedState.onDeck?.id == replacementEpisode.id)
  }

  @Test("retired rate cannot alter replacement playback state")
  func retiredRateCannotAlterReplacementState() async throws {
    let (retiredEpisode, replacementEpisode) = try await Create.twoPodcastEpisodes()

    try await playManager.load(retiredEpisode)
    let retiredObservation = try #require(avPlayer.rateObservations.last)
    try await playManager.load(replacementEpisode)
    retiredObservation.handler(2)

    let currentRate: Float = 1.25
    let observedRates = ThreadSafe<[Float]>([])
    let currentRateObserved = AsyncSemaphore(value: 0)
    let rateStream = sharedState.$playRate.stream()
    let observationTask = Task {
      for await rate in rateStream {
        observedRates { $0.append(rate) }
        if rate == currentRate {
          currentRateObserved.signal()
          return
        }
      }
    }
    defer { observationTask.cancel() }

    playManager.startStreamConsumers()
    avPlayer.setRate(currentRate)
    try await currentRateObserved.waitUnlessCancelled()

    #expect(observedRates().contains(2) == false)
    #expect(sharedState.onDeck?.id == replacementEpisode.id)
  }

  @Test("end notification from retired item cannot finish replacement")
  func retiredEndNotificationCannotFinishReplacement() async throws {
    let (retiredEpisode, replacementEpisode) = try await Create.twoPodcastEpisodes()
    let (nextEpisode, followingEpisode) = try await Create.twoPodcastEpisodes()
    let fakeRepo = try #require(repo as? FakeRepo)
    let notifier = Container.shared.notifier()
    let endNotification = AVPlayerItem.didPlayToEndTimeNotification

    try await playManager.load(retiredEpisode)
    let retiredItem = try #require(avPlayer.current as? FakeAVPlayerItem)

    try await playManager.load(replacementEpisode)
    let replacementItem = try #require(avPlayer.current as? FakeAVPlayerItem)
    try await queue.replace([nextEpisode.id, followingEpisode.id])
    let nextEpisodeObserved = AsyncSemaphore(value: 0)
    let followingEpisodeObserved = AsyncSemaphore(value: 0)
    let onDeckStream = sharedState.$onDeck.stream()
    let observationTask = Task {
      for await onDeck in onDeckStream {
        if onDeck?.id == nextEpisode.id {
          nextEpisodeObserved.signal()
        } else if onDeck?.id == followingEpisode.id {
          followingEpisodeObserved.signal()
          return
        }
      }
    }
    defer { observationTask.cancel() }

    nonisolated(unsafe) let retiredNotification = Notification(
      name: endNotification,
      object: retiredItem
    )
    notifier.continuation(for: endNotification).yield(unsafe retiredNotification)

    nonisolated(unsafe) let replacementNotification = Notification(
      name: endNotification,
      object: replacementItem
    )
    notifier.continuation(for: endNotification).yield(unsafe replacementNotification)

    fakeRepo.clearAllCalls()
    playManager.startStreamConsumers()
    try await nextEpisodeObserved.waitUnlessCancelled()
    let followingEpisodePlaying = AsyncSemaphore(value: 0)
    let playbackStatusStream = sharedState.$playbackStatus.stream()
    let playbackStatusTask = Task {
      for await status in playbackStatusStream where status == .playing {
        guard sharedState.onDeck?.id == followingEpisode.id else { continue }
        followingEpisodePlaying.signal()
        return
      }
    }
    defer { playbackStatusTask.cancel() }

    let nextItem = try #require(avPlayer.current as? FakeAVPlayerItem)
    nonisolated(unsafe) let nextNotification = Notification(
      name: endNotification,
      object: nextItem
    )
    notifier.continuation(for: endNotification).yield(unsafe nextNotification)
    try await followingEpisodeObserved.waitUnlessCancelled()
    try await followingEpisodePlaying.waitUnlessCancelled()

    let finishedEpisodeIDs = fakeRepo.calls(of: MethodCall<Episode.ID>.self)
      .filter { $0.methodName == "markFinished" }
      .map(\.parameters)
    #expect(finishedEpisodeIDs == [replacementEpisode.id, nextEpisode.id])
  }
}
