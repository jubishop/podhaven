// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import MediaPlayer
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Semaphore
import Testing

@testable import PodHaven

@Suite("of audio interruption tests", .container, .timeLimit(.minutes(5)))
@MainActor struct AudioInterruptionTests {
  enum PlayingInterruption: CaseIterable {
    case reported, playerPausedFirst, reportedTwice, itemFailedDuring, routeLostWhilePlaying
  }
  enum DeclinedResume: CaseIterable {
    case pausedBefore, pausedDuring, toggledDuring, earlierEndDeclined
  }
  enum PendingPlayback: CaseIterable { case selection, advanceResolving, advanceLoading }
  enum SystemPause: CaseIterable {
    case routeLost, routeLostAfterPlayerPaused, routeLostAfterUnendedInterruption
  }

  @DynamicInjected(\.fakeAudioSession) private var audioSession
  @DynamicInjected(\.fakeEpisodeAssetLoader) private var episodeAssetLoader
  @DynamicInjected(\.notifier) private var notifier
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.stateManager) private var stateManager

  private var avPlayer: FakeAVPlayer { Container.shared.fakeAVPlayer() }

  init() async throws {
    stateManager.start()
    PlayHelpers.setupCommandHandling()
  }

  @Test(
    "an interruption that began during playback resumes it",
    arguments: PlayingInterruption.allCases
  )
  func interruptionDuringPlaybackResumesIt(interruption: PlayingInterruption) async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()
    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()

    switch interruption {
    case .reported:
      try await PlayHelpers.beginAudioInterruption()
    case .playerPausedFirst:
      // AVPlayer pauses itself for an interruption, possibly before its notification arrives.
      avPlayer.pause()
      try await PlayHelpers.waitFor(.paused)
      try await PlayHelpers.beginAudioInterruption()
    case .reportedTwice:
      try await PlayHelpers.beginAudioInterruption()
      try await PlayHelpers.beginAudioInterruption()
    case .routeLostWhilePlaying:
      // A route whose loss leaves AVPlayer playing keeps its resume, even
      // through a later pause AVPlayer makes before an interruption arrives.
      try await PlayHelpers.sendAudioRouteLoss()
      let associationWindow = await playManager.routeChangeAssociationWindow
      Container.shared.fakeDate().freeze(at: Date().addingTimeInterval(associationWindow + 1))
      avPlayer.pause()
      try await PlayHelpers.waitFor(.paused)
      try await PlayHelpers.beginAudioInterruption()
    case .itemFailedDuring:
      try await PlayHelpers.beginAudioInterruption()
      let failedItem = try #require(avPlayer.current as? FakeAVPlayerItem)
      failedItem.setStatus(.failed)
      try await Wait.until(
        { @MainActor in
          guard let item = avPlayer.current as? FakeAVPlayerItem else { return false }
          return item !== failedItem
        },
        { "Expected recovery to reload the failed item" }
      )
      try await PlayHelpers.waitForOnDeck(podcastEpisode)
    }
    try await PlayHelpers.waitFor(.paused)
    try await PlayHelpers.waitForNowPlayingInfo(
      key: MPNowPlayingInfoPropertyPlaybackRate,
      value: 0.0
    )

    PlayHelpers.endAudioInterruption(shouldResume: true)
    try await PlayHelpers.waitFor(.playing)
    try await PlayHelpers.waitForNowPlayingInfo(
      key: MPNowPlayingInfoPropertyPlaybackRate,
      value: 1.0
    )
  }

  @Test(
    "an interruption ending with shouldResume leaves declined playback paused",
    arguments: DeclinedResume.allCases
  )
  func interruptionLeavesDeclinedPlaybackPaused(declined: DeclinedResume) async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()
    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()

    switch declined {
    case .pausedBefore:
      try await PlayHelpers.pause()
      try await PlayHelpers.beginAudioInterruption()
    case .pausedDuring:
      try await PlayHelpers.beginAudioInterruption()
      await playManager.pause()
    case .toggledDuring:
      try await PlayHelpers.beginAudioInterruption()
      await playManager.toggle()
      await playManager.toggle()
    case .earlierEndDeclined:
      try await PlayHelpers.beginAudioInterruption()
      PlayHelpers.endAudioInterruption(shouldResume: false)
      try await PlayHelpers.beginAudioInterruption()
    }
    let playCount = avPlayer.playCallCount

    PlayHelpers.endAudioInterruption(shouldResume: true)
    // Notifications are handled in order, so a later interruption's pause shows
    // the end was fully handled.
    try await PlayHelpers.beginAudioInterruption()

    #expect(avPlayer.playCallCount == playCount)
  }

  @Test(
    "an interruption ending with shouldResume leaves a system pause paused",
    arguments: SystemPause.allCases
  )
  func interruptionLeavesSystemPausePaused(pause: SystemPause) async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()
    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()

    switch pause {
    case .routeLost:
      try await PlayHelpers.loseAudioRoute()
    case .routeLostAfterPlayerPaused:
      try await PlayHelpers.loseAudioRoute(playerPausesFirst: true)
    case .routeLostAfterUnendedInterruption:
      // iOS doesn't promise an end for every interruption that begins.
      try await PlayHelpers.beginAudioInterruption()
      try await PlayHelpers.play()
      try await PlayHelpers.loseAudioRoute()
    }
    let playCount = avPlayer.playCallCount

    try await PlayHelpers.beginAudioInterruption()
    PlayHelpers.endAudioInterruption(shouldResume: true)
    try await PlayHelpers.beginAudioInterruption()

    #expect(avPlayer.playCallCount == playCount)
  }

  @Test(
    "a route lost during an interruption to a built-in output leaves playback paused",
    arguments: [AVAudioSession.Port.builtInSpeaker, .builtInReceiver]
  )
  func routeLossDuringInterruptionLeavesPlaybackPaused(output: AVAudioSession.Port)
    async throws
  {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()
    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()
    try await PlayHelpers.beginAudioInterruption()
    try await PlayHelpers.waitFor(.paused)
    audioSession.routeOutputs([output])
    try await PlayHelpers.sendAudioRouteLoss()
    let playCount = avPlayer.playCallCount

    PlayHelpers.endAudioInterruption(shouldResume: true)
    // Notifications are handled in order, so a later interruption's pause shows
    // the end was fully handled.
    try await PlayHelpers.beginAudioInterruption()

    #expect(avPlayer.playCallCount == playCount)
  }

  @Test(
    "a route lost during an interruption to another private output keeps its resume",
    arguments: [AVAudioSession.Port.bluetoothHFP, .carAudio]
  )
  func routeLossToPrivateOutputDuringInterruptionResumes(output: AVAudioSession.Port)
    async throws
  {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()
    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()
    try await PlayHelpers.beginAudioInterruption()
    try await PlayHelpers.waitFor(.paused)
    audioSession.routeOutputs([output])
    try await PlayHelpers.sendAudioRouteLoss()

    PlayHelpers.endAudioInterruption(shouldResume: true)

    try await PlayHelpers.waitFor(.playing)
  }

  @Test(
    "an interruption that began before pending playback started resumes it",
    arguments: PendingPlayback.allCases
  )
  func interruptionDuringPendingPlaybackResumesIt(pending: PendingPlayback) async throws {
    await playManager.start()
    let (currentEpisode, incomingEpisode) = try await Create.twoPodcastEpisodes()
    let fakeQueue = try #require(queue as? FakeQueue)
    let phaseStarted = AsyncSemaphore(value: 0)
    let finishPhase = AsyncSemaphore(value: 0)
    defer { finishPhase.signal() }

    switch pending {
    case .selection:
      try await playManager.load(currentEpisode)
    case .advanceResolving, .advanceLoading:
      try await queue.unshift(incomingEpisode.id)
      try await playManager.load(currentEpisode)
      try await PlayHelpers.play()
    }
    switch pending {
    case .advanceResolving:
      fakeQueue.beforeNextEpisode {
        phaseStarted.signal()
        await finishPhase.wait()
      }
    case .selection, .advanceLoading:
      await episodeAssetLoader.respond(to: incomingEpisode.episode.mediaURL) { _ in
        phaseStarted.signal()
        await finishPhase.wait()
        return (true, .seconds(60))
      }
    }
    let selection: Task<PlayManager.SelectionResult, any Error>?
    switch pending {
    case .selection:
      selection = Task { try await playManager.play(incomingEpisode) }
    case .advanceResolving, .advanceLoading:
      selection = nil
      avPlayer.finishEpisode()
    }
    defer { selection?.cancel() }
    try await phaseStarted.waitUnlessCancelled()

    try await PlayHelpers.beginAudioInterruption()
    finishPhase.signal()
    if let selection { #expect(try await selection.valueUnlessCancelled() == .superseded) }
    try await PlayHelpers.waitForOnDeck(incomingEpisode)
    try await PlayHelpers.waitFor(.paused)

    PlayHelpers.endAudioInterruption(shouldResume: true)
    try await PlayHelpers.waitFor(.playing)
  }

  @Test(
    "a selection stopped in preflight leaves the paused on-deck episode paused",
    arguments: PlayHelpers.PreflightStop.allCases
  )
  func preflightStoppedSelectionLeavesOnDeckPaused(stop: PlayHelpers.PreflightStop) async throws {
    await playManager.start()
    let (onDeckEpisode, selectedEpisode) = try await Create.twoPodcastEpisodes()
    try await playManager.load(onDeckEpisode)
    try await PlayHelpers.play()
    try await PlayHelpers.pause()

    let result = try await PlayHelpers.stoppingInPreflight(stop) {
      try await playManager.play(selectedEpisode)
    }
    #expect(result == .unavailable)
    #expect(await playManager.settledOnDeckID == onDeckEpisode.id)
    let playCount = avPlayer.playCallCount

    try await PlayHelpers.beginAudioInterruption()
    PlayHelpers.endAudioInterruption(shouldResume: true)
    try await PlayHelpers.beginAudioInterruption()

    #expect(avPlayer.playCallCount == playCount)
  }

  @Test(
    "a selection stopped in preflight keeps the playing on-deck episode resumable",
    arguments: PlayHelpers.Selection.allCases,
    PlayHelpers.PreflightStop.allCases
  )
  func preflightStoppedSelectionKeepsOnDeckResumable(
    selection: PlayHelpers.Selection,
    stop: PlayHelpers.PreflightStop
  ) async throws {
    await playManager.start()
    let (onDeckEpisode, selectedEpisode) = try await Create.twoPodcastEpisodes()
    try await playManager.load(onDeckEpisode)
    try await PlayHelpers.play()

    try await PlayHelpers.stoppingInPreflight(stop) {
      switch selection {
      case .play: _ = try await playManager.play(selectedEpisode)
      case .load: _ = try await playManager.load(selectedEpisode)
      }
    }
    try await PlayHelpers.beginAudioInterruption()
    try await PlayHelpers.waitFor(.paused)
    PlayHelpers.endAudioInterruption(shouldResume: true)

    try await PlayHelpers.waitFor(.playing)
    #expect(await playManager.settledOnDeckID == onDeckEpisode.id)
  }

  @Test(
    "overlapping selections stopped in preflight keep only a playing on-deck episode resumable",
    arguments: PlayHelpers.overlappingSelections
  )
  func overlappingPreflightStoppedSelectionsKeepOnDeckResumable(
    playback: PlayHelpers.OnDeckPlayback,
    newer: PlayHelpers.Selection,
    stop: PlayHelpers.PreflightStop
  ) async throws {
    await playManager.start()
    let (onDeckEpisode, firstEpisode, secondEpisode) = try await Create.threePodcastEpisodes()
    try await PlayHelpers.overlapSelectionsStoppedInPreflight(
      onDeck: onDeckEpisode,
      first: firstEpisode,
      second: secondEpisode,
      newer: newer,
      stop: stop,
      playback: playback
    )
    let playCount = avPlayer.playCallCount

    try await PlayHelpers.beginAudioInterruption()
    try await PlayHelpers.waitFor(.paused)
    PlayHelpers.endAudioInterruption(shouldResume: true)
    switch playback {
    case .playing:
      try await PlayHelpers.waitFor(.playing)
    case .pausedBefore, .pausedBetween:
      try await PlayHelpers.beginAudioInterruption()
      #expect(avPlayer.playCallCount == playCount)
    }
    #expect(await playManager.settledOnDeckID == onDeckEpisode.id)
  }

  @Test("PodHaven's own session deactivation isn't an interruption")
  func appDeactivationIsNotAnInterruption() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()
    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()

    let pauses = try await pausesBeforeNextPlay {
      PlayHelpers.deactivateAudioSession(source: .app)
      PlayHelpers.deactivateAudioSession(source: .system)
      PlayHelpers.endAudioInterruption(shouldResume: true)
    }
    #expect(pauses == 1)
  }

  @Test("an interruption and its resumption posted together still resume playback")
  func burstOfNotificationsKeepsItsOrder() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()
    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()

    // A suspended app receives everything it missed at once when it runs again.
    let pauses = try await pausesBeforeNextPlay {
      PlayHelpers.deactivateAudioSession(source: .system)
      PlayHelpers.endAudioInterruption(shouldResume: true)
    }
    #expect(pauses == 1)
    try await PlayHelpers.awaitStatus(.playing)
  }

  @Test("interruption notifications missing their context are ignored")
  func interruptionNotificationsMissingContextAreIgnored() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()
    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()

    let pauses = try await pausesBeforeNextPlay {
      notifier.post(AVAudioSession.didBecomeInactiveNotification)
      PlayHelpers.deactivateAudioSession(source: .system)
      notifier.post(AVAudioSession.resumptionRecommendationNotification)
      PlayHelpers.deactivateAudioSession(source: .system)
      PlayHelpers.endAudioInterruption(shouldResume: true)
    }
    #expect(pauses == 2)
  }

  // Notifications are handled in order, so the count covers every one before the resumption.
  private func pausesBeforeNextPlay(_ postNotifications: () -> Void) async throws -> Int {
    let player = avPlayer
    let pauseCount = player.pauseCallCount
    let pauses = AsyncLatch<Int>()
    player.beforeNextPlay = { [unowned player] in
      pauses.open(player.pauseCallCount - pauseCount)
    }
    postNotifications()
    return try await pauses.wait()
  }
}
