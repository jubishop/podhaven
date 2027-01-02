// Copyright Justin Bishop, 2027

import AVFoundation
import AppIntents
import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

@Suite("of playback by widget intents", .container, .timeLimit(.minutes(5)))
@MainActor struct WidgetIntentPlaybackTests {
  @DynamicInjected(\.fakeAudioSession) private var audioSession
  @DynamicInjected(\.fakeEpisodeAssetLoader) private var episodeAssetLoader
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.sharedState) private var sharedState

  init() {
    Container.shared.stateManager().start()
    Container.shared.cacheManager().start()
    PlayHelpers.setupCommandHandling()
  }

  @Test("episode intent reports a failed load")
  func episodeIntentReportsFailedLoad() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    await episodeAssetLoader.respond(
      to: podcastEpisode.episode.mediaURL,
      error: TestError.assetLoadFailure(podcastEpisode)
    )

    await #expect(throws: (any Error).self) {
      let result = try await PlayEpisodeIntent(episodeID: podcastEpisode.id.rawValue).perform()
      withExtendedLifetime(result) {}
    }
  }

  @Test("episode intent recovers its selected target after activation failure")
  func episodeIntentRecoversSelectedTargetAfterActivationFailure() async throws {
    let podcastEpisode = try await Create.podcastEpisode()

    deferActivation()

    let result = try await PlayEpisodeIntent(episodeID: podcastEpisode.id.rawValue).perform()
    withExtendedLifetime(result) {}

    #expect(sharedState.currentEpisodeID == nil)
    #expect(sharedState.onDeck == nil)

    audioSession.activationError { $0 = nil }
    await playManager.restorePersistedEpisodeForForeground()

    try await PlayHelpers.waitForOnDeck(podcastEpisode)
    try await PlayHelpers.waitFor(.playing)
    #expect(sharedState.currentEpisodeID == podcastEpisode.id)
  }

  @Test("episode intent recovers its selected target instead of the prior episode")
  func episodeIntentRecoversSelectedTargetInsteadOfPriorEpisode() async throws {
    let (priorEpisode, selectedEpisode) = try await Create.twoPodcastEpisodes()
    sharedState.currentEpisodeID = priorEpisode.id

    deferActivation()

    let result = try await PlayEpisodeIntent(episodeID: selectedEpisode.id.rawValue).perform()
    withExtendedLifetime(result) {}

    #expect(sharedState.currentEpisodeID == priorEpisode.id)
    #expect(sharedState.onDeck == nil)
    try await PlayHelpers.waitForQueue([])

    audioSession.activationError { $0 = nil }
    await playManager.restorePersistedEpisodeForForeground()

    try await PlayHelpers.waitForOnDeck(selectedEpisode)
    try await PlayHelpers.waitFor(.playing)
    #expect(sharedState.currentEpisodeID == selectedEpisode.id)
    try await PlayHelpers.waitForQueue([priorEpisode])
  }

  @Test("play pause intent rolls back widget status when activation is deferred")
  func playPauseIntentRollsBackWidgetStatusWhenActivationIsDeferred() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let widgetState = Container.shared.widgetState()
    sharedState.currentEpisodeID = podcastEpisode.id
    widgetState.playbackStatus = .stopped

    deferActivation()

    let result = try await PlayPauseIntent(playing: true).perform()
    withExtendedLifetime(result) {}

    #expect(sharedState.currentEpisodeID == podcastEpisode.id)
    #expect(sharedState.onDeck == nil)
    #expect(sharedState.playbackStatus == .stopped)
    #expect(widgetState.playbackStatus == .stopped)

    audioSession.activationError { $0 = nil }
    await playManager.restorePersistedEpisodeForForeground()

    try await PlayHelpers.waitForOnDeck(podcastEpisode)
    try await PlayHelpers.waitFor(.playing)
    #expect(sharedState.currentEpisodeID == podcastEpisode.id)
  }

  @Test("the widget play intent returns once Play's reload starts playback")
  func widgetPlayIntentReturnsOnceReloadPlays() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    sharedState.currentEpisodeID = podcastEpisode.id
    deferActivation()
    await playManager.start()
    try #require(sharedState.onDeck == nil)
    audioSession.activationError { $0 = nil }

    let result = try await PlayPauseIntent(playing: true).perform()
    withExtendedLifetime(result) {}

    #expect(sharedState.onDeck?.id == podcastEpisode.id)
    #expect(Container.shared.fakeAVPlayer().timeControlStatus == .playing)
    try await PlayHelpers.waitFor(.playing)
  }

  @Test("the widget follows playback that stalls and recovers after its play intent")
  func widgetFollowsStalledPlayback() async throws {
    let avPlayer = Container.shared.fakeAVPlayer()
    let sleeper = Container.shared.fakeSleeper()
    let podcastEpisode = try await Create.podcastEpisode(
      Create.unsavedEpisode(cachedFilename: "widget-intent.mp3")
    )
    #expect(try await playManager.load(podcastEpisode))

    try await LogCapture.withSink { sink in
      let result = try await PlayPauseIntent(playing: true).perform()
      withExtendedLifetime(result) {}
      try await PlayHelpers.waitFor(.playing)
      #expect(
        sink.captured()
          .contains {
            $0.message.contains("event=playPauseIntent requestedPlaying=true appState=active")
          }
      )
    }

    avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
    try await waitForWidgetStatus(.waiting)
    try await sleeper.waitForSleepRequests(for: .seconds(1))
    await sleeper.advanceTime(by: .seconds(1))
    try await waitForWidgetStatus(.playing)
    #expect(avPlayer.playCallCount == 2)
  }

  private func waitForWidgetStatus(_ status: PlaybackStatus) async throws {
    let widgetState = Container.shared.widgetState()
    try await Wait.until(
      { widgetState.playbackStatus == status },
      { "Expected widget status \(status), got \(widgetState.playbackStatus)" }
    )
  }

  // Another app that owns audio makes iOS refuse the activation.
  private func deferActivation() {
    audioSession.activationError {
      $0 = NSError(
        domain: NSOSStatusErrorDomain,
        code: AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue
      )
    }
  }
}
