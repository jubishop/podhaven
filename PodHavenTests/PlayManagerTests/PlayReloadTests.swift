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

@Suite("of Play reload tests", .container, .timeLimit(.minutes(5)))
@MainActor struct PlayReloadTests {
  @DynamicInjected(\.fakeAudioSession) private var audioSession
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.fakeEpisodeAssetLoader) private var episodeAssetLoader
  @DynamicInjected(\.playManager) private var playManager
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
  private var repo: FakeRepo { Container.shared.fakeRepo() }

  init() async throws {
    stateManager.start()
    cacheManager.start()
    PlayHelpers.setupCommandHandling()
  }

  enum Reload: CaseIterable {
    case failedRestoreRecovery, mediaServicesResetRecovery, deferredRestore
  }

  enum Command: CaseIterable {
    case pause, togglePlayPause
  }

  @Test(
    "a remote pause or toggle during Play's reload leaves the episode paused",
    arguments: Reload.allCases,
    Command.allCases
  )
  func remoteCommandDuringReloadLeavesEpisodePaused(reload: Reload, command: Command)
    async throws
  {
    let podcastEpisode = try await awaitReload(reload)
    let playCount = avPlayer.playCallCount
    let assetStarted = AsyncSemaphore(value: 0)
    let finishAsset = AsyncSemaphore(value: 0)
    await episodeAssetLoader.respond(to: podcastEpisode.episode.mediaURL) { [duration] _ in
      assetStarted.signal()
      await finishAsset.wait()
      return (true, duration)
    }
    defer { finishAsset.signal() }

    try await interruptPlayReload(with: command, once: assetStarted)
    finishAsset.signal()

    try await PlayHelpers.waitForCurrentItem(podcastEpisode.episode.mediaURL)
    try await PlayHelpers.waitForOnDeck(podcastEpisode)
    try await PlayHelpers.waitFor(.paused)
    #expect(avPlayer.timeControlStatus == .paused)
    #expect(avPlayer.playCallCount == playCount)
  }

  @Test(
    "a remote pause or toggle during Play's failing reload keeps the episode On Deck",
    arguments: Reload.allCases,
    Command.allCases
  )
  func remoteCommandDuringFailingReloadKeepsEpisodeOnDeck(reload: Reload, command: Command)
    async throws
  {
    let podcastEpisode = try await awaitReload(reload)
    let mediaURL = podcastEpisode.episode.mediaURL
    let assetStarted = AsyncSemaphore(value: 0)
    let failAsset = AsyncSemaphore(value: 0)
    await episodeAssetLoader.respond(to: mediaURL) { _ in
      assetStarted.signal()
      await failAsset.wait()
      throw TestError.assetLoadFailure(podcastEpisode)
    }
    defer { failAsset.signal() }

    try await interruptPlayReload(with: command, once: assetStarted)
    failAsset.signal()

    try await PlayHelpers.waitForOnDeck(podcastEpisode)
    try await PlayHelpers.waitFor(.paused)
    try await PlayHelpers.waitForQueue([])

    await episodeAssetLoader.respond(to: mediaURL, data: (true, duration))
    mpRemoteCommandCenter.firePlay()
    try await PlayHelpers.waitForCurrentItem(mediaURL)
    try await PlayHelpers.waitFor(.playing)
  }

  @Test("deleting an episode during its recovery reload ends the reload without an alert")
  func deletionDuringRecoveryReloadIsQuiet() async throws {
    let podcastEpisode = try await PlayHelpers.awaitOnDeckRecoveryReload(
      .failedRestore,
      duration: duration,
      currentTime: savedTime
    )
    let assetStarted = AsyncLatch<Void>()
    let finishAsset = AsyncLatch<Void>()
    await episodeAssetLoader.respond(to: podcastEpisode.episode.mediaURL) { [duration] _ in
      assetStarted.open()
      try await finishAsset.wait()
      return (true, duration)
    }
    let reload = try #require(await playManager.play())
    try await assetStarted.wait()

    #expect(try await Container.shared.podcastDeleter().delete(podcastEpisode.podcast.id))
    finishAsset.open()
    try await reload.valueUnlessCancelled()

    #expect(Container.shared.alert().config == nil)
    #expect(sharedState.onDeck == nil)
    #expect(sharedState.playbackStatus == .stopped)
  }

  @Test(
    "a second play during a recovery reload's audio-session setup joins the reload",
    arguments: [OnDeckRecoveryState.Cause.failedRestore, .mediaServicesReset]
  )
  func secondPlayDuringRecoveryReloadJoinsIt(cause: OnDeckRecoveryState.Cause) async throws {
    let podcastEpisode = try await PlayHelpers.awaitOnDeckRecoveryReload(
      cause,
      duration: duration,
      currentTime: savedTime
    )
    let mediaURL = podcastEpisode.episode.mediaURL
    let loadCount = await episodeAssetLoader.responseCount(for: mediaURL)
    PlayHelpers.failAudioSessionConfiguration()
    mpRemoteCommandCenter.firePlay()
    try await PlayHelpers.waitForFailedAudioSessionConfigurationAttempt()
    let playRevision = playManager.playbackRequestRevision

    await playManager.play()

    #expect(playManager.playbackRequestRevision == playRevision)
    try await PlayHelpers.recoverAudioSessionConfiguration()
    try await PlayHelpers.awaitStatus(.playing)
    try await PlayHelpers.waitForOnDeck(podcastEpisode)
    #expect(await episodeAssetLoader.responseCount(for: mediaURL) == loadCount + 1)
  }

  enum InFlightLoad: CaseIterable {
    case idle, otherEpisode, recoveryReload
  }

  @Test(
    "a play during a selection's recovery lookup plays the selection",
    arguments: InFlightLoad.allCases,
    [OnDeckRecoveryState.Cause.failedRestore, .mediaServicesReset]
  )
  func playDuringSelectionRecoveryLookupPlaysSelection(
    inFlight: InFlightLoad,
    cause: OnDeckRecoveryState.Cause
  ) async throws {
    _ = try await PlayHelpers.awaitOnDeckRecoveryReload(
      cause,
      duration: duration,
      currentTime: savedTime
    )
    let (otherEpisode, selectedEpisode) = try await Create.twoPodcastEpisodes()
    let inFlightLoad: Task<Void, any Error>?
    switch inFlight {
    case .idle:
      inFlightLoad = nil
    case .otherEpisode:
      PlayHelpers.failAudioSessionConfiguration()
      inFlightLoad = Task { try await playManager.play(otherEpisode) }
    case .recoveryReload:
      PlayHelpers.failAudioSessionConfiguration()
      let reload = await playManager.play()
      inFlightLoad = Task { await reload?.value }
    }
    if inFlightLoad != nil {
      try await PlayHelpers.waitForFailedAudioSessionConfigurationAttempt()
    }

    repo.podcastEpisodeFetchHold.holdNext()
    let selection = Task { try await playManager.play(selectedEpisode) }
    defer { selection.cancel() }
    try await repo.podcastEpisodeFetchHold.awaitParked()

    await playManager.play()
    audioSession.configurationErrors([])
    repo.podcastEpisodeFetchHold.release()

    #expect(try await selection.valueUnlessCancelled() == .ready)
    try await PlayHelpers.waitForOnDeck(selectedEpisode)
    try await PlayHelpers.waitFor(.playing)
    try await inFlightLoad?.valueUnlessCancelled()
  }

  @Test(
    "the widget play intent returns once Play's reload starts playback",
    arguments: Reload.allCases
  )
  func widgetPlayIntentReturnsOnceReloadPlays(reload: Reload) async throws {
    let podcastEpisode = try await awaitReload(reload)

    let result = try await PlayPauseIntent(playing: true).perform()
    withExtendedLifetime(result) {}

    #expect(sharedState.onDeck?.id == podcastEpisode.id)
    #expect(avPlayer.timeControlStatus == .playing)
    try await PlayHelpers.waitFor(.playing)
  }

  // MARK: - Helpers

  private func interruptPlayReload(with command: Command, once assetStarted: AsyncSemaphore)
    async throws
  {
    mpRemoteCommandCenter.firePlay()
    try await assetStarted.waitUnlessCancelled()
    let playRevision = playManager.playbackRequestRevision
    switch command {
    case .pause: mpRemoteCommandCenter.firePause()
    case .togglePlayPause: mpRemoteCommandCenter.fireTogglePlayPause()
    }
    try await Wait.until(
      { await playManager.playbackRequestRevision != playRevision },
      { "Expected the remote \(command) to run while the reload is suspended" }
    )
  }

  private func awaitReload(_ reload: Reload) async throws -> PodcastEpisode {
    switch reload {
    case .failedRestoreRecovery:
      return try await PlayHelpers.awaitOnDeckRecoveryReload(
        .failedRestore,
        duration: duration,
        currentTime: savedTime
      )
    case .mediaServicesResetRecovery:
      return try await PlayHelpers.awaitOnDeckRecoveryReload(
        .mediaServicesReset,
        duration: duration,
        currentTime: savedTime
      )
    case .deferredRestore:
      let podcastEpisode = try await Create.podcastEpisode()
      sharedState.currentEpisodeID = podcastEpisode.id
      audioSession.activationError {
        $0 = NSError(
          domain: NSOSStatusErrorDomain,
          code: AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue
        )
      }
      await playManager.start()
      try #require(sharedState.onDeck == nil)
      audioSession.activationError { $0 = nil }
      return podcastEpisode
    }
  }
}
