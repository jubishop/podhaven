// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Semaphore
import Tagged
import Testing

@testable import PodHaven

@Suite("Active stream cache swaps", .container, .timeLimit(.minutes(5)))
@MainActor struct CacheSwapTests {
  enum Trigger: CaseIterable {
    case pause, buffering, seek
  }

  enum CacheFailure: CaseIterable {
    case badContent, transient

    var error: any Error {
      switch self {
      case .badContent: AVError(.fileFormatNotRecognized)
      case .transient: CocoaError(.fileReadNoPermission)
      }
    }
  }

  init() {
    Container.shared.stateManager().start()
    Container.shared.cacheManager().start()
    PlayHelpers.setupCommandHandling()
  }

  private func streaming() async throws -> (PodcastEpisode, FakeAVPlayer) {
    let episode = try await Create.podcastEpisode()
    try await Container.shared.playManager().play(episode)
    try await PlayHelpers.waitFor(.playing)
    let player = try #require(Container.shared.avPlayer() as? FakeAVPlayer)
    player.resetTimeOnReplacement = true
    player.advanceTime(to: .seconds(12))
    try await PlayHelpers.waitFor(.seconds(12))
    await Container.shared.playManager().setRate(1.5)
    let task = try await CacheHelpers.waitForDownloadTask(episode.id)
    try await CacheHelpers.simulateBackgroundFinish(task)
    _ = try await CacheHelpers.waitForCached(episode.id)
    return (try #require(try await Container.shared.repo().podcastEpisode(episode.id)), player)
  }

  @Test(
    "a failed cached load keeps the active stream without loading it again",
    arguments: Trigger.allCases,
    CacheFailure.allCases
  )
  func failedCacheLoadPreservesStream(trigger: Trigger, failure: CacheFailure) async throws {
    try await LogCapture.withSink { sink in
      let (episode, player) = try await streaming()
      let cachedURL = try #require(episode.episode.cachedURL)
      let mediaURL = episode.episode.mediaURL
      let originalItem = try #require(player.current)
      let podPlayer = Container.shared.podAVPlayer()
      let repo = Container.shared.repo()
      let originalSource = podPlayer.playbackSnapshot().source
      let originalSeeks = player.seekRequests.count
      let loader = Container.shared.fakeEpisodeAssetLoader()
      let cachedLoads = await loader.responseCount(for: cachedURL)
      let remoteLoads = await loader.responseCount(for: mediaURL)
      let remoteDuration = CMTime.seconds(episode.episode.duration.seconds + 60)
      await loader.respond(to: cachedURL, error: failure.error)
      await loader.respond(to: mediaURL, data: (true, remoteDuration))

      switch trigger {
      case .pause:
        await Container.shared.playManager().pause()
      case .buffering:
        player.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      case .seek:
        await Container.shared.playManager().seek(to: .seconds(20))
      }
      try await Wait.until {
        await loader.responseCount(for: mediaURL) > remoteLoads
          || sink.captured()
            .contains {
              $0.message == "swapToCached: swapped to cached version"
                || $0.message.hasPrefix(
                  "swapToCached: keeping active stream because the cached asset is unavailable"
                )
            }
      } _: {
        "Cache swap did not finish"
      }
      if trigger == .seek {
        try await PlayHelpers.waitFor(.seconds(20))
        try await PlayHelpers.waitForPeriodicTimeObserver()
      }

      #expect(player.current === originalItem)
      #expect(podPlayer.playbackSnapshot().source == originalSource)
      #expect(player.currentTime() == .seconds(trigger == .seek ? 20 : 12))
      #expect(player.seekRequests.count == originalSeeks + (trigger == .seek ? 1 : 0))
      #expect(player.rate == (trigger == .pause ? 0 : 1.5))
      switch trigger {
      case .pause: #expect(player.timeControlStatus == .paused)
      case .buffering:
        #expect(player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
        #expect(player.reasonForWaitingToPlay == .evaluatingBufferingRate)
      case .seek: #expect(player.timeControlStatus == .playing)
      }
      #expect(!sink.captured().contains { $0.message == "swapToCached: swapped to cached version" })
      #expect(await loader.responseCount(for: cachedURL) == cachedLoads + 1)
      #expect(await loader.responseCount(for: mediaURL) == remoteLoads)
      #expect(try await repo.episode(episode.id)?.duration == episode.episode.duration)
      let files = try #require(Container.shared.fileManager() as? FakeFileManager)
      switch failure {
      case .badContent:
        #expect(try await repo.episode(episode.id)?.cachedURL == nil)
        #expect(!files.fileExists(at: cachedURL.rawValue))
        try await CacheHelpers.waitForDownloading(episode.id)
        _ = try await CacheHelpers.waitForDownloadTask(episode.id)
      case .transient:
        let stored = try #require(try await repo.episode(episode.id))
        #expect(stored.cachedURL == cachedURL)
        #expect(!stored.downloading)
        #expect(files.fileExists(at: cachedURL.rawValue))
      }

      await Container.shared.playManager().seek(to: .seconds(24))
      try await PlayHelpers.waitFor(.seconds(24))
      try await PlayHelpers.waitForPeriodicTimeObserver()
      #expect(player.current === originalItem)
      #expect(
        await loader.responseCount(for: cachedURL)
          == cachedLoads + (failure == .transient ? 2 : 1)
      )
      #expect(await loader.responseCount(for: mediaURL) == remoteLoads)
      #expect(try await repo.episode(episode.id)?.duration == episode.episode.duration)
    }
  }

  @Test("a pause during failed cache loading preserves the pending manual seek")
  func pauseDuringManualSeek() async throws {
    let (episode, player) = try await streaming()
    let cachedURL = try #require(episode.episode.cachedURL)
    let originalItem = try #require(player.current)
    let loadStarted = AsyncSemaphore(value: 0)
    let finishLoad = AsyncSemaphore(value: 0)
    let seekStarted = AsyncSemaphore(value: 0)
    let finishSeek = AsyncSemaphore(value: 0)
    await Container.shared.fakeEpisodeAssetLoader()
      .respond(to: cachedURL) { _ in
        loadStarted.signal()
        await finishLoad.wait()
        throw TestError.assetLoadFailure(episode)
      }
    player.seekHandler = { _ in
      seekStarted.signal()
      await finishSeek.wait()
      return true
    }
    let seek = Task { await Container.shared.playManager().seek(to: .seconds(20)) }
    defer {
      seek.cancel()
      finishLoad.signal()
      finishSeek.signal()
    }
    try await loadStarted.waitUnlessCancelled()
    await Container.shared.playManager().pause()
    finishLoad.signal()
    try await seek.valueUnlessCancelled()
    try await seekStarted.waitUnlessCancelled()

    #expect(player.current === originalItem)
    #expect(player.currentTime() == .seconds(12))
    #expect(player.timeControlStatus == .paused)
    #expect(player.seekRequests.last == .seconds(20))
    finishSeek.signal()
    try await PlayHelpers.waitForPeriodicTimeObserver()
    #expect(player.currentTime() == .seconds(20))
    #expect(player.timeControlStatus == .paused)
    #expect(try await Container.shared.repo().episode(episode.id)?.currentTime == .seconds(20))
  }

  @Test("a seek publishes its target while its cache swap loads the cached file")
  func seekPublishesTargetDuringCacheSwap() async throws {
    let (episode, player) = try await streaming()
    let cachedURL = try #require(episode.episode.cachedURL)
    let originalSeeks = player.seekRequests.count
    let loadStarted = AsyncSemaphore(value: 0)
    let finishLoad = AsyncSemaphore(value: 0)
    await Container.shared.fakeEpisodeAssetLoader()
      .respond(to: cachedURL) { _ in
        loadStarted.signal()
        await finishLoad.wait()
        return (true, .seconds(60))
      }
    let seekTime = CMTime.seconds(20)
    let seek = Task { await Container.shared.playManager().seek(to: seekTime) }
    defer {
      seek.cancel()
      finishLoad.signal()
    }
    try await loadStarted.waitUnlessCancelled()

    try await PlayHelpers.waitFor(seekTime)
    #expect(player.seekRequests.count == originalSeeks)

    finishLoad.signal()
    try await seek.valueUnlessCancelled()
    try await PlayHelpers.waitForCurrentItem(cachedURL)
    try await PlayHelpers.waitForPeriodicTimeObserver()
    #expect(player.currentTime() == seekTime)
  }

  @Test("a skip during an earlier seek's cache swap moves from that seek's target")
  func skipDuringCacheSwapMovesFromPendingTarget() async throws {
    let (episode, player) = try await streaming()
    let cachedURL = try #require(episode.episode.cachedURL)
    let originalSeeks = player.seekRequests.count
    let loadStarted = AsyncSemaphore(value: 0)
    let finishLoad = AsyncSemaphore(value: 0)
    await Container.shared.fakeEpisodeAssetLoader()
      .respond(to: cachedURL) { _ in
        loadStarted.signal()
        await finishLoad.wait()
        return (true, .seconds(60))
      }
    defer {
      finishLoad.signal()
      finishLoad.signal()
    }
    let firstSkip = Task { await Container.shared.playManager().seekForward(5) }
    try await loadStarted.waitUnlessCancelled()
    let secondSkip = Task { await Container.shared.playManager().seekForward(5) }
    try await loadStarted.waitUnlessCancelled()

    finishLoad.signal()
    finishLoad.signal()
    try await firstSkip.valueUnlessCancelled()
    try await secondSkip.valueUnlessCancelled()
    try await PlayHelpers.waitForCurrentItem(cachedURL)
    try await PlayHelpers.waitForPeriodicTimeObserver()
    #expect(player.seekRequests.count == originalSeeks + 1)
    #expect(player.seekRequests.last == .seconds(22))
    #expect(player.currentTime() == .seconds(22))
  }

  @Test("a seek lands while its cache swap's duration save waits for the writer")
  func seekLandsWhileCacheSwapDurationSaveWaits() async throws {
    let (episode, player) = try await streaming()
    let cachedURL = try #require(episode.episode.cachedURL)
    let cachedDuration = CMTime.seconds(episode.episode.duration.seconds + 60)
    await Container.shared.fakeEpisodeAssetLoader()
      .respond(to: cachedURL, data: (true, cachedDuration))
    let repo = try #require(Container.shared.repo() as? FakeRepo)
    repo.durationUpdateHold.hold()
    defer { repo.durationUpdateHold.release() }
    let seekTime = CMTime.seconds(20)
    let seek = Task { await Container.shared.playManager().seek(to: seekTime) }
    try await repo.durationUpdateHold.waitForParked()

    try await PlayHelpers.waitFor(seekTime)
    try await PlayHelpers.waitForCurrentItem(cachedURL)
    try await Wait.until(
      { @MainActor in player.currentTime() == seekTime },
      { @MainActor in "Expected the seek to land at \(seekTime), got \(player.currentTime())" }
    )
    try await seek.valueUnlessCancelled()
    try await PlayHelpers.waitForPeriodicTimeObserver()
    #expect(try await repo.episode(episode.id)?.duration == episode.episode.duration)

    repo.durationUpdateHold.release()
    try await PlayHelpers.waitForEpisode(episode.id, attribute: \.duration, toBe: cachedDuration)
  }

  @Test("valid local swaps still work when optional silence metadata fails")
  func localSwapWithoutSilenceMetadata() async throws {
    try await LogCapture.withSink { sink in
      let (episode, player) = try await streaming()
      let cachedURL = try #require(episode.episode.cachedURL)
      let originalItem = try #require(player.current)
      try await Container.shared.appDB().unsafeTestDB
        .write { db in
          try db.execute(sql: "DELETE FROM cachedAudioContent")
          try db.execute(
            sql: """
              CREATE TEMP TRIGGER fail_swap_metadata BEFORE INSERT ON cachedAudioContent
              BEGIN SELECT RAISE(ABORT, 'metadata unavailable'); END
              """
          )
        }

      await Container.shared.playManager().seek(to: .seconds(20))
      try await PlayHelpers.waitForCurrentItem(cachedURL)
      try await PlayHelpers.waitForPeriodicTimeObserver()

      #expect(player.current !== originalItem)
      #expect(player.currentTime() == .seconds(20))
      #expect(player.timeControlStatus == .playing)
      #expect(player.rate == 1.5)
      #expect(try await Container.shared.repo().episode(episode.id)?.cachedURL == cachedURL)
      #expect(sink.captured().contains { $0.message.contains("Silence metadata unavailable") })
      #expect(sink.captured().contains { $0.message == "swapToCached: swapped to cached version" })
    }
  }
}
