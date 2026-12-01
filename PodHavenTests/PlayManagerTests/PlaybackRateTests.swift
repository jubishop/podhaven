// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import FactoryTesting
import Foundation
import MediaPlayer
import Testing

@testable import PodHaven

@Suite("of Playback rate tests", .container)
@MainActor struct PlaybackRateTests {
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.playManager) private var playManager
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

  // MARK: - Playback Rate

  @Test("setting rate while playing changes rate immediately")
  func settingRateWhilePlayingChangesRateImmediately() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await playManager.load(podcastEpisode)
    await playManager.play()
    try await PlayHelpers.waitFor(.playing)

    let newRate: Float = 1.5
    await playManager.setRate(newRate)

    #expect(avPlayer.rate == newRate)
    #expect(sharedState.playRate == newRate)
  }

  @Test("setting rate while waiting to play changes rate immediately")
  func settingRateWhileWaitingToPlayChangesRateImmediately() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await playManager.load(podcastEpisode)
    await playManager.play()
    avPlayer.waitingToPlay()
    try await PlayHelpers.waitFor(.waiting)

    let newRate: Float = 2.0
    await playManager.setRate(newRate)

    #expect(avPlayer.rate == newRate)
    #expect(sharedState.playRate == newRate)
  }

  @Test("setting rate while paused only changes default rate")
  func settingRateWhilePausedOnlyChangesDefaultRate() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await playManager.load(podcastEpisode)
    try await PlayHelpers.waitFor(.paused)

    let newRate: Float = 1.75
    await playManager.setRate(newRate)

    // Rate should still be 0 when paused
    #expect(avPlayer.rate == 0.0)
    // But sharedState.playRate should be updated
    #expect(sharedState.playRate == newRate)

    // Verify defaultRate was changed by playing and checking the rate
    await playManager.play()
    try await PlayHelpers.waitFor(.playing)
    #expect(avPlayer.rate == newRate)
  }

  @Test("sharedState playRate always updates regardless of playback status")
  func sharedStatePlayRateAlwaysUpdatesRegardlessOfPlaybackStatus() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await playManager.load(podcastEpisode)

    // Test when paused
    try await PlayHelpers.waitFor(.paused)
    let pausedRate: Float = 1.25
    await playManager.setRate(pausedRate)
    #expect(sharedState.playRate == pausedRate)

    // Test when playing
    await playManager.play()
    try await PlayHelpers.waitFor(.playing)
    let playingRate: Float = 1.5
    await playManager.setRate(playingRate)
    #expect(sharedState.playRate == playingRate)

    // Test when paused again
    await playManager.pause()
    try await PlayHelpers.waitFor(.paused)
    let pausedAgainRate: Float = 2.0
    await playManager.setRate(pausedAgainRate)
    #expect(sharedState.playRate == pausedAgainRate)
  }

  @Test("loading into a paused player shows the loaded rate before playback")
  func loadingIntoPausedPlayerShowsLoadedRate() async throws {
    await playManager.start()
    let earlier = try await Create.podcastEpisode()
    let loaded = try await Create.podcastEpisode(
      UnsavedPodcastEpisode(
        unsavedPodcast: try Create.unsavedPodcast(defaultPlaybackRate: 1.25),
        unsavedEpisode: try Create.unsavedEpisode()
      )
    )
    try await playManager.load(earlier)
    await playManager.play()
    try await PlayHelpers.waitFor(.playing)
    await playManager.setRate(2)
    await playManager.pause()
    try await PlayHelpers.waitFor(.paused)

    try await playManager.load(loaded)

    try await PlayHelpers.waitForOnDeck(loaded)
    #expect(avPlayer.rate == 0)
    #expect(avPlayer.defaultRate == 1.25)
    #expect(sharedState.playRate == 1.25)
  }

  @Test("a load during playback keeps playing at the loaded rate")
  func loadDuringPlaybackPlaysAtLoadedRate() async throws {
    await playManager.start()
    let earlier = try await Create.podcastEpisode()
    let loaded = try await Create.podcastEpisode(
      UnsavedPodcastEpisode(
        unsavedPodcast: try Create.unsavedPodcast(defaultPlaybackRate: 1.25),
        unsavedEpisode: try Create.unsavedEpisode()
      )
    )
    try await playManager.load(earlier)
    await playManager.play()
    try await PlayHelpers.waitFor(.playing)
    await playManager.setRate(2)

    try await playManager.load(loaded)

    try await PlayHelpers.waitForOnDeck(loaded)
    try await PlayHelpers.waitFor(.playing)
    #expect(avPlayer.rate == 1.25)
    #expect(sharedState.playRate == 1.25)
  }

  @Test("a restored episode shows the global default rate before playback")
  func restoredEpisodeShowsGlobalDefaultRate() async throws {
    userSettings.$defaultPlaybackRate.new(1.5)
    let podcastEpisode = try await Create.podcastEpisode()
    sharedState.currentEpisodeID = podcastEpisode.id

    await playManager.start()

    try await PlayHelpers.waitForOnDeck(podcastEpisode)
    try await PlayHelpers.waitFor(.paused)
    #expect(avPlayer.rate == 0)
    #expect(avPlayer.defaultRate == 1.5)
    #expect(sharedState.playRate == 1.5)
  }

  @Test("media services recovery of an episode that hasn't played applies its loaded rate")
  func mediaServicesRecoveryBeforePlaybackKeepsLoadedRate() async throws {
    await playManager.start()
    let earlier = try await Create.podcastEpisode()
    let loaded = try await Create.podcastEpisode(
      UnsavedPodcastEpisode(
        unsavedPodcast: try Create.unsavedPodcast(defaultPlaybackRate: 1.25),
        unsavedEpisode: try Create.unsavedEpisode()
      )
    )
    try await playManager.load(earlier)
    await playManager.setRate(2)
    try await playManager.load(loaded)
    let loadedPlayer = avPlayer

    Container.shared.notifier()
      .continuation(for: AVAudioSession.mediaServicesWereResetNotification)
      .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))
    try await Wait.until(
      { await avPlayer != loadedPlayer },
      { "Expected a new AVPlayer after the media services reset" }
    )
    try await Wait.until(
      { @MainActor in Container.shared.alert().config?.title == "Audio Services Restarted" },
      { @MainActor in "Expected an audio-services reset explanation" }
    )

    await playManager.play()

    try await PlayHelpers.waitFor(.playing)
    #expect(avPlayer.rate == 1.25)
    #expect(sharedState.playRate == 1.25)
  }

  @Test("default playback rate set before initialization is used when playing")
  func defaultPlaybackRateSetBeforeInitializationIsUsedWhenPlaying() async throws {

    // Set default playback rate before starting playManager
    userSettings.$defaultPlaybackRate.new(1.5)

    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await playManager.load(podcastEpisode)
    await playManager.play()
    try await PlayHelpers.waitFor(.playing)

    // Verify the rate matches the default we set
    #expect(avPlayer.rate == 1.5)
    try await PlayHelpers.waitForPlayRate(1.5)
    try await PlayHelpers.waitForNowPlayingInfo(
      key: MPNowPlayingInfoPropertyDefaultPlaybackRate,
      value: 1.5
    )
  }

  @Test("podcast with defaultPlaybackRate uses that rate when loaded and played")
  func podcastWithDefaultPlaybackRateUsesThatRateWhenLoadedAndPlayed() async throws {

    await playManager.start()

    // Create a podcast with a specific defaultPlaybackRate
    let customRate: Double = 1.75
    let podcastEpisode = try await Create.podcastEpisode(
      UnsavedPodcastEpisode(
        unsavedPodcast: try Create.unsavedPodcast(defaultPlaybackRate: customRate),
        unsavedEpisode: try Create.unsavedEpisode()
      )
    )

    try await playManager.load(podcastEpisode)
    await playManager.play()
    try await PlayHelpers.waitFor(.playing)

    // Verify both SharedState and AVPlayer use the podcast's defaultPlaybackRate
    try await PlayHelpers.waitForPlayRate(Float(customRate))
    #expect(avPlayer.rate == Float(customRate))
    try await PlayHelpers.waitForNowPlayingInfo(
      key: MPNowPlayingInfoPropertyDefaultPlaybackRate,
      value: customRate
    )
  }

  @Test(
    "changing defaultPlaybackRate updates MPNowPlayingInfoPropertyDefaultPlaybackRate for new episodes"
  )
  func changingDefaultPlaybackRateUpdatesMPNowPlayingInfoPropertyDefaultPlaybackRateForNewEpisodes()
    async throws
  {
    userSettings.$defaultPlaybackRate.new(1.0)
    await playManager.start()
    let (firstEpisode, secondEpisode, thirdEpisode) = try await Create.threePodcastEpisodes()

    // Load first episode with default rate of 1.0
    try await playManager.load(firstEpisode)
    try await PlayHelpers.waitForNowPlayingInfo(
      key: MPNowPlayingInfoPropertyDefaultPlaybackRate,
      value: 1.0
    )

    // Change the default playback rate - current episode should keep its rate
    userSettings.$defaultPlaybackRate.new(1.5)

    // The currently loaded episode should NOT update (it has its own defaultPlaybackRate)
    // Verify it still has 1.0
    try await PlayHelpers.waitForNowPlayingInfo(
      key: MPNowPlayingInfoPropertyDefaultPlaybackRate,
      value: 1.0
    )

    // Load a new episode - it should use the updated default rate
    try await playManager.load(secondEpisode)
    try await PlayHelpers.waitForNowPlayingInfo(
      key: MPNowPlayingInfoPropertyDefaultPlaybackRate,
      value: 1.5
    )

    // Change it again
    userSettings.$defaultPlaybackRate.new(2.0)

    // Current episode should still have 1.5
    try await PlayHelpers.waitForNowPlayingInfo(
      key: MPNowPlayingInfoPropertyDefaultPlaybackRate,
      value: 1.5
    )

    // Load another new episode - it should use the new default rate of 2.0
    try await playManager.load(thirdEpisode)
    try await PlayHelpers.waitForNowPlayingInfo(
      key: MPNowPlayingInfoPropertyDefaultPlaybackRate,
      value: 2.0
    )
  }
}
