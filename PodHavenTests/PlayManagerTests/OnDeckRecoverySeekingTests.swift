// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of On Deck recovery seeking tests", .container, .timeLimit(.minutes(5)))
@MainActor struct OnDeckRecoverySeekingTests {
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.fakeEpisodeAssetLoader) private var episodeAssetLoader
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.stateManager) private var stateManager

  private let duration = CMTime.seconds(240)
  private let savedTime = CMTime.seconds(100)

  private var avPlayer: FakeAVPlayer {
    Container.shared.fakeAVPlayer()
  }
  private var mpRemoteCommandCenter: FakeMPRemoteCommandCenter {
    Container.shared.fakeMPRemoteCommandCenter()
  }

  init() async throws {
    stateManager.start()
    cacheManager.start()
    PlayHelpers.setupCommandHandling()
  }

  @Test(
    "seeks and skips awaiting a recovery reload move the position Play resumes from",
    arguments: [OnDeckRecoveryState.Cause.failedRestore, .mediaServicesReset]
  )
  func seeksAndSkipsMoveResumePosition(cause: OnDeckRecoveryState.Cause) async throws {
    let podcastEpisode = try await awaitRecoveryReload(cause)

    await playManager.seekForward(30)
    try await waitForPosition(.seconds(130), of: podcastEpisode)

    await playManager.seekBackward(15)
    try await waitForPosition(.seconds(115), of: podcastEpisode)

    let scrubTime = CMTime.seconds(180)
    await playManager.seek(to: scrubTime)
    try await waitForPosition(scrubTime, of: podcastEpisode)

    await playManager.play()

    try await PlayHelpers.awaitStatus(.playing)
    try await PlayHelpers.waitForOnDeck(podcastEpisode)
    #expect(avPlayer.seekRequests.last == scrubTime)
    try await PlayHelpers.waitFor(scrubTime)
  }

  @Test(
    "a skip past the end awaiting a recovery reload lands at the duration",
    arguments: [OnDeckRecoveryState.Cause.failedRestore, .mediaServicesReset]
  )
  func skipPastEndLandsAtDuration(cause: OnDeckRecoveryState.Cause) async throws {
    let podcastEpisode = try await awaitRecoveryReload(cause)

    await playManager.seekForward(duration.seconds)

    try await waitForPosition(duration, of: podcastEpisode)
    #expect(sharedState.onDeck?.id == podcastEpisode.id)
    let episode = try #require(try await repo.episode(podcastEpisode.id))
    #expect(!episode.finished)
  }

  @Test(
    "remote skips and scrubs awaiting a recovery reload move the position",
    arguments: [OnDeckRecoveryState.Cause.failedRestore, .mediaServicesReset]
  )
  func remoteSkipsAndScrubsMovePosition(cause: OnDeckRecoveryState.Cause) async throws {
    let podcastEpisode = try await awaitRecoveryReload(cause)

    mpRemoteCommandCenter.fireSkipForward(30)
    try await waitForPosition(.seconds(130), of: podcastEpisode)

    mpRemoteCommandCenter.fireSkipBackward(15)
    try await waitForPosition(.seconds(115), of: podcastEpisode)

    // The episode is well past its start, so a scrub to its end is deliberate.
    let nearEnd = duration - .seconds(1)
    mpRemoteCommandCenter.fireSeek(to: nearEnd.seconds)
    try await waitForPosition(nearEnd, of: podcastEpisode)
  }

  @Test(
    "a reload resumes from the latest recovery seek whose save lands after the asset load",
    arguments: [OnDeckRecoveryState.Cause.failedRestore, .mediaServicesReset]
  )
  func reloadResumesFromLatestSeekSavedAfterAssetLoad(cause: OnDeckRecoveryState.Cause)
    async throws
  {
    let podcastEpisode = try await awaitRecoveryReload(cause)
    let fakeRepo = try #require(repo as? FakeRepo)
    defer { fakeRepo.currentTimeUpdateHold.release() }
    fakeRepo.currentTimeUpdateHold.hold()
    PlayHelpers.failAudioSessionConfiguration()
    let reload = await playManager.play()
    try await PlayHelpers.waitForFailedAudioSessionConfigurationAttempt()

    let firstSeek = Task { await playManager.seek(to: .seconds(130)) }
    try await fakeRepo.currentTimeUpdateHold.waitForParked()
    let latestTime = CMTime.seconds(160)
    let secondSeek = Task { await playManager.seek(to: latestTime) }
    try await PlayHelpers.waitFor(latestTime)

    try await PlayHelpers.recoverAudioSessionConfiguration()
    try await PlayHelpers.waitForCurrentItem(podcastEpisode.episode.mediaURL)
    fakeRepo.currentTimeUpdateHold.release()
    try await firstSeek.valueUnlessCancelled()
    try await secondSeek.valueUnlessCancelled()
    try await reload?.valueUnlessCancelled()

    try await PlayHelpers.awaitStatus(.playing)
    try await PlayHelpers.waitForOnDeck(podcastEpisode)
    #expect(avPlayer.seekRequests.last == latestTime)
    try await waitForPosition(latestTime, of: podcastEpisode)
  }

  enum FailedLoad: CaseIterable {
    case recoveryReload, selection
  }

  @Test(
    "a load that fails after a recovery seek restores On Deck at that seek",
    arguments: FailedLoad.allCases,
    [OnDeckRecoveryState.Cause.failedRestore, .mediaServicesReset]
  )
  func failedLoadRestoresOnDeckAtRecoverySeek(
    failedLoad: FailedLoad,
    cause: OnDeckRecoveryState.Cause
  ) async throws {
    let podcastEpisode = try await awaitRecoveryReload(cause)
    let incoming =
      switch failedLoad {
      case .recoveryReload: podcastEpisode
      case .selection: try await Create.podcastEpisode()
      }
    await episodeAssetLoader.respond(
      to: incoming.episode.mediaURL,
      error: TestError.assetLoadFailure(incoming)
    )
    PlayHelpers.failAudioSessionConfiguration()
    let load = Task {
      switch failedLoad {
      case .recoveryReload:
        let reload = await playManager.play()
        await reload?.value
      case .selection:
        _ = try await playManager.play(incoming)
      }
    }
    try await PlayHelpers.waitForFailedAudioSessionConfigurationAttempt()

    let seekTime = CMTime.seconds(130)
    await playManager.seek(to: seekTime)
    try await waitForPosition(seekTime, of: podcastEpisode)

    try await PlayHelpers.recoverAudioSessionConfiguration()
    switch failedLoad {
    case .recoveryReload: try await load.valueUnlessCancelled()
    case .selection:
      await #expect(throws: (any Error).self) { try await load.valueUnlessCancelled() }
    }

    try await PlayHelpers.waitForOnDeck(podcastEpisode)
    try await PlayHelpers.waitFor(.paused)
    try await waitForPosition(seekTime, of: podcastEpisode)

    await playManager.seekForward(30)
    try await waitForPosition(seekTime + .seconds(30), of: podcastEpisode)
  }

  // MARK: - Helpers

  private func awaitRecoveryReload(_ cause: OnDeckRecoveryState.Cause) async throws
    -> PodcastEpisode
  {
    try await PlayHelpers.awaitOnDeckRecoveryReload(
      cause,
      duration: duration,
      currentTime: savedTime
    )
  }

  private func waitForPosition(_ time: CMTime, of podcastEpisode: PodcastEpisode)
    async throws
  {
    try await PlayHelpers.waitFor(time)
    try await PlayHelpers.waitForEpisode(podcastEpisode.id, attribute: \.currentTime, toBe: time)
  }
}
