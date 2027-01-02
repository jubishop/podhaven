// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import Foundation
import MediaPlayer
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of Next track command tests", .container)
@MainActor struct NextTrackCommandTests {
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.fakeEpisodeAssetLoader) private var episodeAssetLoader
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.stateManager) private var stateManager
  @DynamicInjected(\.userSettings) private var userSettings

  private var mpRemoteCommandCenter: FakeMPRemoteCommandCenter {
    Container.shared.fakeMPRemoteCommandCenter()
  }

  init() async throws {
    stateManager.start()
    cacheManager.start()
    PlayHelpers.setupCommandHandling()
  }

  // MARK: - Next Track Command

  @Test("nextTrackCommand is disabled when queue is empty")
  func nextTrackCommandIsDisabledWhenQueueIsEmpty() async throws {
    userSettings.$nextTrackBehavior.new(.nextEpisode)

    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await playManager.load(podcastEpisode)

    // Wait for queue observation to update command state
    try await Wait.until(
      { @MainActor in self.mpRemoteCommandCenter.nextTrack.isEnabled == false },
      { "Expected nextTrackCommand to be disabled when queue is empty" }
    )
  }

  @Test("nextTrackCommand is enabled when queue has episodes")
  func nextTrackCommandIsEnabledWhenQueueHasEpisodes() async throws {
    userSettings.$nextTrackBehavior.new(.nextEpisode)

    await playManager.start()
    let (playingEpisode, queuedEpisode) = try await Create.twoPodcastEpisodes()

    try await queue.unshift(queuedEpisode.id)
    try await playManager.load(playingEpisode)

    // Wait for queue observation to update command state
    try await Wait.until(
      { @MainActor in self.mpRemoteCommandCenter.nextTrack.isEnabled == true },
      { "Expected nextTrackCommand to be enabled when queue has episodes" }
    )
  }

  @Test("nextTrackCommand is disabled after queue becomes empty")
  func nextTrackCommandIsDisabledAfterQueueBecomesEmpty() async throws {
    userSettings.$nextTrackBehavior.new(.nextEpisode)

    await playManager.start()
    let (playingEpisode, queuedEpisode) = try await Create.twoPodcastEpisodes()

    try await queue.unshift(queuedEpisode.id)
    try await playManager.load(playingEpisode)

    // Wait for nextTrackCommand to be enabled
    try await Wait.until(
      { @MainActor in self.mpRemoteCommandCenter.nextTrack.isEnabled == true },
      { "Expected nextTrackCommand to be enabled" }
    )

    // Remove episode from queue
    try await queue.dequeue(queuedEpisode.id)

    // Wait for nextTrackCommand to be disabled
    try await Wait.until(
      { @MainActor in self.mpRemoteCommandCenter.nextTrack.isEnabled == false },
      { "Expected nextTrackCommand to be disabled after queue becomes empty" }
    )
  }

  @Test("nextTrackCommand advances to next episode when enabled")
  func nextTrackCommandAdvancesToNextEpisodeWhenEnabled() async throws {
    userSettings.$nextTrackBehavior.new(.nextEpisode)

    await playManager.start()
    let (playingEpisode, queuedEpisode) = try await Create.twoPodcastEpisodes()

    try await queue.unshift(queuedEpisode.id)
    try await playManager.load(playingEpisode)
    await playManager.play()

    // Wait for nextTrackCommand to be enabled
    try await Wait.until(
      { @MainActor in self.mpRemoteCommandCenter.nextTrack.isEnabled == true },
      { "Expected nextTrackCommand to be enabled" }
    )

    // Fire next track command
    mpRemoteCommandCenter.fireNextTrack()

    // Verify we advanced to the next episode
    try await PlayHelpers.waitForOnDeck(queuedEpisode)
    try await PlayHelpers.waitFor(.playing)
    try await PlayHelpers.waitForCurrentItem(queuedEpisode.episode.mediaURL)
  }

  @Test("queue count updates MPNowPlayingInfoPropertyPlaybackQueueCount")
  func queueCountUpdatesMPNowPlayingInfoPropertyPlaybackQueueCount() async throws {
    userSettings.$nextTrackBehavior.new(.nextEpisode)

    await playManager.start()
    let (playingEpisode, queuedEpisode1, queuedEpisode2) =
      try await Create.threePodcastEpisodes()

    try await playManager.load(playingEpisode)

    // Wait for queue count to be 1 (current item only)
    try await PlayHelpers.waitForNowPlayingInfo(
      key: MPNowPlayingInfoPropertyPlaybackQueueCount,
      value: 1
    )

    // Add first episode to queue
    try await queue.unshift(queuedEpisode1.id)

    // Wait for queue count to be 2 (current + 1 queued)
    try await PlayHelpers.waitForNowPlayingInfo(
      key: MPNowPlayingInfoPropertyPlaybackQueueCount,
      value: 2
    )

    // Add second episode to queue
    try await queue.unshift(queuedEpisode2.id)

    // Wait for queue count to be 3 (current + 2 queued)
    try await PlayHelpers.waitForNowPlayingInfo(
      key: MPNowPlayingInfoPropertyPlaybackQueueCount,
      value: 3
    )

    // Remove first episode from queue
    try await queue.dequeue(queuedEpisode1.id)

    // Wait for queue count to be 2 (current + 1 queued)
    try await PlayHelpers.waitForNowPlayingInfo(
      key: MPNowPlayingInfoPropertyPlaybackQueueCount,
      value: 2
    )

    // Remove second episode from queue
    try await queue.dequeue(queuedEpisode2.id)

    // Wait for queue count to be 1 (current item only)
    try await PlayHelpers.waitForNowPlayingInfo(
      key: MPNowPlayingInfoPropertyPlaybackQueueCount,
      value: 1
    )
  }

  @Test("nextTrackCommand disables when queue empties while paused")
  func nextTrackCommandDisablesWhenQueueEmptiesWhilePaused() async throws {
    userSettings.$nextTrackBehavior.new(.nextEpisode)

    await playManager.start()
    let (currentEpisode, queuedEpisode) = try await Create.twoPodcastEpisodes()

    try await queue.unshift(queuedEpisode.id)
    try await playManager.load(currentEpisode)
    await playManager.play()
    try await PlayHelpers.waitFor(.playing)

    // Ensure initial state reflects both current and queued episodes
    try await PlayHelpers.waitForNowPlayingInfo(
      key: MPNowPlayingInfoPropertyPlaybackQueueCount,
      value: 2
    )
    try await Wait.until(
      { @MainActor in self.mpRemoteCommandCenter.nextTrack.isEnabled == true },
      { "Expected nextTrackCommand to start enabled" }
    )

    await playManager.pause()
    try await PlayHelpers.waitFor(.paused)

    try await queue.dequeue(queuedEpisode.id)

    // Queue is empty but current episode remains paused
    try await Wait.until(
      { @MainActor in self.mpRemoteCommandCenter.nextTrack.isEnabled == false },
      { "Expected nextTrackCommand to disable when queue becomes empty" }
    )
    try await PlayHelpers.waitForNowPlayingInfo(
      key: MPNowPlayingInfoPropertyPlaybackQueueCount,
      value: 1
    )

    await playManager.finishEpisode(currentEpisode.id)

    try await Wait.until(
      { @MainActor in self.mpRemoteCommandCenter.nextTrack.isEnabled == false },
      { "Expected nextTrackCommand to stay disabled after finishing with empty queue" }
    )
    try await PlayHelpers.waitForNoNowPlayingInfo()
  }

  // MARK: - Next Episode Previous Track

  @Test("previousTrackCommand is disabled without OnDeck")
  func previousTrackCommandIsDisabledWithoutOnDeck() async throws {
    userSettings.$nextTrackBehavior.new(.nextEpisode)

    await playManager.start()

    try await Wait.until(
      { @MainActor in self.mpRemoteCommandCenter.previousTrack.isEnabled == false },
      { "Expected previousTrack to be disabled without OnDeck" }
    )
  }

  @Test("previousTrackCommand disables after OnDeck clears")
  func previousTrackCommandDisablesAfterOnDeckClears() async throws {
    userSettings.$nextTrackBehavior.new(.nextEpisode)

    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await playManager.load(podcastEpisode)

    try await Wait.until(
      { @MainActor in self.mpRemoteCommandCenter.previousTrack.isEnabled == true },
      { "Expected previousTrack to be enabled with OnDeck" }
    )

    await playManager.stop()

    try await PlayHelpers.waitForOnDeck(nil)
    try await Wait.until(
      { @MainActor in self.mpRemoteCommandCenter.previousTrack.isEnabled == false },
      { "Expected previousTrack to be disabled after OnDeck clears" }
    )
  }

  @Test("nextEpisode mode previousTrack is enabled")
  func nextEpisodeModePreviousTrackIsEnabled() async throws {
    userSettings.$nextTrackBehavior.new(.nextEpisode)

    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await playManager.load(podcastEpisode)

    try await Wait.until(
      { @MainActor in self.mpRemoteCommandCenter.previousTrack.isEnabled == true },
      { "Expected previousTrack to be enabled in nextEpisode mode" }
    )
  }

  @Test("nextEpisode mode previousTrack seeks to zero")
  func nextEpisodeModePreviousTrackSeeksToZero() async throws {
    userSettings.$nextTrackBehavior.new(.nextEpisode)

    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    let duration = CMTime.seconds(240)
    await episodeAssetLoader.respond(
      to: podcastEpisode.episode.mediaURL,
      data: (true, duration)
    )
    try await playManager.load(podcastEpisode)
    await playManager.play()
    try await PlayHelpers.waitFor(.playing)

    let startTime = CMTime.seconds(60)
    await playManager.seek(to: startTime)
    try await PlayHelpers.waitFor(startTime)

    mpRemoteCommandCenter.firePreviousTrack()

    try await PlayHelpers.waitFor(.zero)
    try await PlayHelpers.waitForOnDeck(podcastEpisode)
  }
}
