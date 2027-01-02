// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Semaphore
import Tagged
import Testing

@testable import PodHaven

@Suite("of Seeking tests", .container, .timeLimit(.minutes(5)))
@MainActor struct SeekingTests {
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.fakeEpisodeAssetLoader) private var episodeAssetLoader
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.repo) private var repo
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

  // MARK: - Seeking

  @Test("seeking updates current time")
  func seekingUpdatesCurrentTime() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    let duration = CMTime.seconds(240)
    await episodeAssetLoader.respond(
      to: podcastEpisode.episode.mediaURL,
      data: (true, duration)
    )
    try await playManager.load(podcastEpisode)

    let originalTime = CMTime.seconds(120)
    await playManager.seek(to: originalTime)
    try await PlayHelpers.waitFor(originalTime)
    #expect(await PlayHelpers.nowPlayingCurrentTime == originalTime)
    #expect(await PlayHelpers.nowPlayingProgress == originalTime.seconds / duration.seconds)

    let skipAmount = Double(30)
    let skipTime = CMTimeAdd(originalTime, CMTime.seconds(skipAmount))
    await playManager.seekForward(skipAmount)
    try await PlayHelpers.waitFor(skipTime)
    #expect(await PlayHelpers.nowPlayingCurrentTime == skipTime)
    #expect(await PlayHelpers.nowPlayingProgress == skipTime.seconds / duration.seconds)

    let rewindAmount = Double(15)
    let rewindTime = CMTimeSubtract(skipTime, CMTime.seconds(rewindAmount))
    await playManager.seekBackward(rewindAmount)
    try await PlayHelpers.waitFor(rewindTime)
    #expect(await PlayHelpers.nowPlayingCurrentTime == rewindTime)
    #expect(await PlayHelpers.nowPlayingProgress == rewindTime.seconds / duration.seconds)
  }

  @Test("skipping past either end of the episode clamps the seek")
  func skippingPastEitherEndClampsSeek() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    let duration = CMTime.seconds(240)
    await episodeAssetLoader.respond(
      to: podcastEpisode.episode.mediaURL,
      data: (true, duration)
    )
    try await playManager.load(podcastEpisode)

    await playManager.seek(to: .seconds(230))
    try await PlayHelpers.waitFor(.seconds(230))
    await playManager.seekForward(30)
    try await PlayHelpers.waitFor(duration)
    #expect(avPlayer.seekRequests.last == duration)
    #expect(sharedState.onDeck?.maxPlaybackTime == duration)
    #expect(await PlayHelpers.nowPlayingCurrentTime == duration)
    #expect(await PlayHelpers.nowPlayingProgress == 1.0)

    await playManager.seek(to: .seconds(10))
    try await PlayHelpers.waitFor(.seconds(10))
    await playManager.seekBackward(30)
    try await PlayHelpers.waitFor(.zero)
    #expect(avPlayer.seekRequests.last == .zero)
    #expect(await PlayHelpers.nowPlayingCurrentTime == .zero)
    #expect(await PlayHelpers.nowPlayingProgress == 0.0)

    let seekCount = avPlayer.seekRequests.count
    await playManager.seek(to: .invalid)
    #expect(avPlayer.seekRequests.count == seekCount)
  }

  @Test("skipping after playback passes the estimated duration still moves forward")
  func skippingAfterPlaybackPassesEstimatedDurationMovesForward() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    let estimatedDuration = CMTime.seconds(240)
    await episodeAssetLoader.respond(
      to: podcastEpisode.episode.mediaURL,
      data: (true, estimatedDuration)
    )
    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()

    let overrunTime = CMTime.seconds(300)
    avPlayer.advanceTime(to: overrunTime)
    try await PlayHelpers.waitFor(overrunTime)

    await playManager.seekForward(30)
    try await PlayHelpers.waitFor(.seconds(330))
    #expect(avPlayer.seekRequests.last == .seconds(330))

    await playManager.seekBackward(15)
    try await PlayHelpers.waitFor(.seconds(315))
    #expect(avPlayer.seekRequests.last == .seconds(315))
  }

  @Test("loading resumes a saved position past the estimated duration")
  func loadingResumesSavedPositionPastEstimatedDuration() async throws {
    await playManager.start()
    let savedTime = CMTime.seconds(300)
    let podcastEpisode = try await Create.podcastEpisode(
      try Create.unsavedEpisode(currentTime: savedTime)
    )
    await episodeAssetLoader.respond(
      to: podcastEpisode.episode.mediaURL,
      data: (true, .seconds(240))
    )

    try await playManager.load(podcastEpisode)
    #expect(avPlayer.seekRequests.last == savedTime)
    try await PlayHelpers.waitFor(savedTime)
  }

  @Test("failed seeks restore observation and pending seeks suppress time updates")
  func timeUpdateEventsAreIgnoredWhileSeeking() async throws {
    await playManager.start()
    let (failedEpisode, successfulEpisode) = try await Create.twoPodcastEpisodes()

    try await playManager.load(failedEpisode)

    // A failed seek must restore observation at the actual position.
    avPlayer.seekHandler = { _ in false }
    let failedSeekTime = CMTime.seconds(60)
    await playManager.seek(to: failedSeekTime)
    try await PlayHelpers.waitForPeriodicTimeObserver()
    avPlayer.advanceTime(to: .seconds(3))
    try await PlayHelpers.waitFor(.seconds(3))

    await episodeAssetLoader.respond(
      to: successfulEpisode.episode.mediaURL,
      data: (true, CMTime.seconds(120))
    )
    try await playManager.load(successfulEpisode)

    // While a seek is in progress, we will ignore time advancement until its success
    let seekSemaphore = AsyncSemaphore(value: 0)
    avPlayer.seekHandler = { _ in
      await seekSemaphore.wait()
      return true
    }
    let successfulSeekTime = CMTimeAdd(failedSeekTime, CMTime.seconds(30))
    await playManager.seek(to: successfulSeekTime)
    #expect(!PlayHelpers.hasPeriodicTimeObservation())

    // Our seek finishes successfully so time advancement observation is back
    seekSemaphore.signal()
    try await PlayHelpers.waitForPeriodicTimeObserver()
    let advancedTime = CMTimeAdd(successfulSeekTime, CMTime.seconds(10))
    avPlayer.advanceTime(to: advancedTime)  // Actually Triggers
    try await PlayHelpers.waitFor(advancedTime)
  }

  @Test("seeking saves current time to database")
  func seekingSavesCurrentTimeToDatabase() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    let duration = CMTime.seconds(240)
    await episodeAssetLoader.respond(
      to: podcastEpisode.episode.mediaURL,
      data: (true, duration)
    )
    try await playManager.load(podcastEpisode)

    var seekTime = CMTime.seconds(120)
    await playManager.seek(to: seekTime)
    try await PlayHelpers.waitFor(seekTime)
    try await PlayHelpers.waitForEpisode(
      podcastEpisode.id,
      attribute: \.currentTime,
      toBe: seekTime
    )

    seekTime = CMTime.seconds(60)
    await playManager.seek(to: seekTime)
    try await PlayHelpers.waitFor(seekTime)
    try await PlayHelpers.waitForEpisode(
      podcastEpisode.id,
      attribute: \.currentTime,
      toBe: seekTime
    )
  }

  @Test("time updates resume after a seek lands while its save waits for the writer")
  func timeUpdatesResumeWhileSeekSaveWaits() async throws {
    let (podcastEpisode, fakeRepo) = try await playing()
    defer { fakeRepo.currentTimeUpdateHold.release() }
    fakeRepo.currentTimeUpdateHold.hold()

    let seekTime = CMTime.seconds(120)
    await playManager.seek(to: seekTime)
    try await fakeRepo.currentTimeUpdateHold.waitForParked()
    try await PlayHelpers.waitForPeriodicTimeObserver()
    avPlayer.advanceTime(to: .seconds(122))
    try await PlayHelpers.waitFor(.seconds(122))
    #expect(try await repo.episode(podcastEpisode.id)?.currentTime == .zero)

    fakeRepo.currentTimeUpdateHold.release()
    try await PlayHelpers.waitForEpisode(
      podcastEpisode.id,
      attribute: \.currentTime,
      toBe: seekTime
    )
    try await waitForTickSave(at: .seconds(123), count: 1, fakeRepo)
    #expect(fakeRepo.calls(of: PlaybackUpdate.self).map(\.parameters.playedFrom) == [seekTime])
  }

  @Test("a tick save that finishes after a seek lands can't pull the heard range back")
  func lateTickSaveKeepsSeekPosition() async throws {
    let (podcastEpisode, fakeRepo) = try await playing()
    defer {
      fakeRepo.currentTimeUpdateHold.release()
      fakeRepo.playbackUpdateHold.release()
    }
    fakeRepo.playbackUpdateHold.hold()
    fakeRepo.currentTimeUpdateHold.hold()
    avPlayer.advanceTime(to: .seconds(3))
    try await fakeRepo.playbackUpdateHold.waitForParked()

    let seekTime = CMTime.seconds(120)
    await playManager.seek(to: seekTime)
    try await fakeRepo.currentTimeUpdateHold.waitForParked()
    // The writer finishes saves in the order they started.
    fakeRepo.playbackUpdateHold.releaseFirst()
    try await PlayHelpers.waitForEpisode(
      podcastEpisode.id,
      attribute: \.currentTime,
      toBe: .seconds(3)
    )
    try await waitForTickSave(at: .seconds(123), count: 2, fakeRepo)
    #expect(
      fakeRepo.calls(of: PlaybackUpdate.self).map(\.parameters.playedFrom) == [.zero, seekTime]
    )

    fakeRepo.currentTimeUpdateHold.release()
    try await PlayHelpers.waitForEpisode(
      podcastEpisode.id,
      attribute: \.currentTime,
      toBe: seekTime
    )
    fakeRepo.playbackUpdateHold.release()
    try await PlayHelpers.waitForEpisode(
      podcastEpisode.id,
      attribute: \.currentTime,
      toBe: .seconds(123)
    )
  }

  @Test("a pause save that finishes after a seek lands can't pull the heard range back")
  func latePauseSaveKeepsSeekPosition() async throws {
    let (podcastEpisode, fakeRepo) = try await playing()
    defer {
      fakeRepo.currentTimeUpdateHold.release()
      fakeRepo.playbackUpdateHold.release()
    }
    avPlayer.advanceTime(to: .seconds(2))
    try await PlayHelpers.waitFor(.seconds(2))
    fakeRepo.playbackUpdateHold.hold()
    fakeRepo.currentTimeUpdateHold.hold()
    let pausing = Task { await playManager.pause() }
    try await fakeRepo.currentTimeUpdateHold.waitForParked()

    let seekTime = CMTime.seconds(120)
    await playManager.seek(to: seekTime)
    try await fakeRepo.currentTimeUpdateHold.waitForParked(count: 2)
    // The writer finishes saves in the order they started.
    fakeRepo.currentTimeUpdateHold.releaseFirst()
    try await pausing.valueUnlessCancelled()
    try await PlayHelpers.play()
    try await waitForTickSave(at: .seconds(123), count: 1, fakeRepo)
    #expect(fakeRepo.calls(of: PlaybackUpdate.self).map(\.parameters.playedFrom) == [seekTime])

    fakeRepo.currentTimeUpdateHold.release()
    try await PlayHelpers.waitForEpisode(
      podcastEpisode.id,
      attribute: \.currentTime,
      toBe: seekTime
    )
    fakeRepo.playbackUpdateHold.release()
    try await PlayHelpers.waitForEpisode(
      podcastEpisode.id,
      attribute: \.currentTime,
      toBe: .seconds(123)
    )
  }

  private typealias PlaybackUpdate = MethodCall<
    (episodeID: Episode.ID, currentTime: CMTime, playedFrom: CMTime, now: Date)
  >

  private func playing() async throws -> (PodcastEpisode, FakeRepo) {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()
    let fakeRepo = try #require(repo as? FakeRepo)
    await episodeAssetLoader.respond(
      to: podcastEpisode.episode.mediaURL,
      data: (true, .seconds(240))
    )
    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()
    fakeRepo.clearAllCalls()
    return (podcastEpisode, fakeRepo)
  }

  // Keeps ticking, as playback does, until a tick starts its save.
  private func waitForTickSave(at time: CMTime, count: Int, _ fakeRepo: FakeRepo) async throws {
    let avPlayer = avPlayer
    try await Wait.until(
      { @MainActor in
        avPlayer.advanceTime(to: time)
        return fakeRepo.calls(of: PlaybackUpdate.self).count >= count
      },
      { "Expected \(count) playback saves by \(time)" }
    )
  }

  @Test("seek cache swap cannot replace a newer episode")
  func seekCacheSwapCannotReplaceNewerEpisode() async throws {
    await playManager.start()
    let (seekingEpisode, incomingEpisode) = try await Create.twoPodcastEpisodes()

    try await playManager.load(seekingEpisode)
    try await repo.updateCachedFilename(
      seekingEpisode.id,
      cachedFilename: "cached-seeking-episode.mp3"
    )
    let updatedSeekingEpisode = try #require(
      try await repo.podcastEpisode(seekingEpisode.id)
    )
    let cachedURL = try #require(updatedSeekingEpisode.episode.cachedURL)
    let swapStarted = AsyncSemaphore(value: 0)
    let finishSwap = AsyncSemaphore(value: 0)
    await episodeAssetLoader.respond(to: cachedURL) { _ in
      swapStarted.signal()
      await finishSwap.wait()
      return (true, .seconds(60))
    }

    let staleSeek = Task { await playManager.seek(to: .seconds(20)) }
    defer {
      staleSeek.cancel()
      finishSwap.signal()
    }
    try await swapStarted.waitUnlessCancelled()

    try await playManager.load(incomingEpisode)
    finishSwap.signal()
    try await staleSeek.valueUnlessCancelled()

    #expect(PlayHelpers.currentAssetURL == incomingEpisode.episode.mediaURL.rawValue)
    #expect(sharedState.onDeck?.id == incomingEpisode.id)
  }

  @Test("newer seek owns overlapping same-episode cache swap")
  func newerSeekOwnsOverlappingSameEpisodeCacheSwap() async throws {
    try await LogCapture.withSink { sink in
      await playManager.start()
      let podcastEpisode = try await Create.podcastEpisode()
      let originalTime = CMTime.seconds(20)
      let soughtTime = CMTime.seconds(50)
      await episodeAssetLoader.respond(
        to: podcastEpisode.episode.mediaURL,
        data: (true, .seconds(60))
      )

      try await playManager.load(podcastEpisode)
      try await PlayHelpers.play()
      avPlayer.advanceTime(to: originalTime)
      try await PlayHelpers.waitFor(originalTime)
      try await repo.updateCachedFilename(
        podcastEpisode.id,
        cachedFilename: "cached-overlapping-swap.mp3"
      )
      let updatedEpisode = try #require(try await repo.podcastEpisode(podcastEpisode.id))
      let cachedURL = try #require(updatedEpisode.episode.cachedURL)

      let cachedLoadCount = ThreadSafe(0)
      let firstLoadStarted = AsyncSemaphore(value: 0)
      let secondLoadStarted = AsyncSemaphore(value: 0)
      let finishFirstLoad = AsyncSemaphore(value: 0)
      let finishSecondLoad = AsyncSemaphore(value: 0)
      await episodeAssetLoader.respond(to: cachedURL) { _ in
        let loadNumber = cachedLoadCount { count in
          count += 1
          return count
        }
        if loadNumber == 1 {
          firstLoadStarted.signal()
          await finishFirstLoad.wait()
        } else {
          secondLoadStarted.signal()
          await finishSecondLoad.wait()
        }
        return (true, .seconds(60))
      }

      let seekTimes = ThreadSafe<[CMTime]>([])
      avPlayer.seekHandler = { time in
        seekTimes { $0.append(time) }
        return true
      }

      avPlayer.waitingToPlay()
      try await firstLoadStarted.waitUnlessCancelled()
      let seekTask = Task { await playManager.seek(to: soughtTime) }
      defer {
        seekTask.cancel()
        finishFirstLoad.signal()
        finishSecondLoad.signal()
      }
      try await secondLoadStarted.waitUnlessCancelled()

      finishSecondLoad.signal()
      try await seekTask.valueUnlessCancelled()
      try await Wait.until(
        { @MainActor in avPlayer.currentTimeValue == soughtTime },
        { @MainActor in
          "Expected newer seek at \(soughtTime), got \(avPlayer.currentTimeValue)"
        }
      )
      let soughtItem = try #require(avPlayer.current as? FakeAVPlayerItem)

      finishFirstLoad.signal()
      try await Wait.until(
        {
          let swapLogs = sink.captured()
            .filter {
              $0.label == "Play/avPlayer" && $0.message.contains("swapToCached:")
            }
          let staleSourceRejected = swapLogs.contains {
            $0.message.contains("source retired")
          }
          return swapLogs.count >= 2 && (staleSourceRejected || seekTimes().count >= 2)
        },
        { "Expected both overlapping swaps to finish" }
      )

      #expect((avPlayer.current as? FakeAVPlayerItem) === soughtItem)
      #expect(avPlayer.currentTimeValue == soughtTime)
      #expect(seekTimes() == [soughtTime])
    }
  }

  @Test("newer seek owns overlapping same-episode requests")
  func newerSeekOwnsOverlappingSameEpisodeRequests() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()
    let olderTime = CMTime.seconds(20)
    let newerTime = CMTime.seconds(50)
    await episodeAssetLoader.respond(
      to: podcastEpisode.episode.mediaURL,
      data: (true, .seconds(60))
    )

    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()
    try await repo.updateCachedFilename(
      podcastEpisode.id,
      cachedFilename: "cached-overlapping-seeks.mp3"
    )
    let updatedEpisode = try #require(try await repo.podcastEpisode(podcastEpisode.id))
    let cachedURL = try #require(updatedEpisode.episode.cachedURL)

    let cachedLoadCount = ThreadSafe(0)
    let olderLoadStarted = AsyncSemaphore(value: 0)
    let newerLoadStarted = AsyncSemaphore(value: 0)
    let finishOlderLoad = AsyncSemaphore(value: 0)
    let finishNewerLoad = AsyncSemaphore(value: 0)
    await episodeAssetLoader.respond(to: cachedURL) { _ in
      let loadNumber = cachedLoadCount { count in
        count += 1
        return count
      }
      if loadNumber == 1 {
        olderLoadStarted.signal()
        await finishOlderLoad.wait()
      } else {
        newerLoadStarted.signal()
        await finishNewerLoad.wait()
      }
      return (true, .seconds(60))
    }

    let olderSeek = Task { await playManager.seek(to: olderTime) }
    defer {
      olderSeek.cancel()
      finishOlderLoad.signal()
      finishNewerLoad.signal()
    }
    try await olderLoadStarted.waitUnlessCancelled()

    let newerSeek = Task { await playManager.seek(to: newerTime) }
    defer { newerSeek.cancel() }
    try await newerLoadStarted.waitUnlessCancelled()

    finishNewerLoad.signal()
    try await newerSeek.valueUnlessCancelled()
    finishOlderLoad.signal()
    try await olderSeek.valueUnlessCancelled()

    #expect(avPlayer.seekRequests == [newerTime])
  }

  @Test("seek completion cannot save time to a newer episode")
  func seekCompletionCannotSaveTimeToNewerEpisode() async throws {
    await playManager.start()
    let (seekingEpisode, incomingEpisode) = try await Create.twoPodcastEpisodes()
    let fakeRepo = try #require(repo as? FakeRepo)

    try await playManager.load(seekingEpisode)
    let seekStarted = AsyncSemaphore(value: 0)
    let finishSeek = AsyncSemaphore(value: 0)
    avPlayer.seekHandler = { _ in
      seekStarted.signal()
      await finishSeek.wait()
      return true
    }
    defer {
      finishSeek.signal()
    }

    await playManager.seek(to: .seconds(1))
    try await seekStarted.waitUnlessCancelled()
    try await playManager.load(incomingEpisode)
    fakeRepo.clearAllCalls()

    let completedBefore = avPlayer.completedSeekCount
    finishSeek.signal()
    try await Wait.until(
      { @MainActor in avPlayer.completedSeekCount > completedBefore },
      { "Late seek completion did not arrive" }
    )
    await Task.yield()
    _ = try await repo.episode(incomingEpisode.id)

    try fakeRepo.expectNoCall(methodName: "updateCurrentTime")
    let storedIncomingEpisode = try #require(try await repo.episode(incomingEpisode.id))
    #expect(storedIncomingEpisode.currentTime == .zero)
  }
}
