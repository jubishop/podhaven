// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import FactoryTesting
import Foundation
import GRDB
import Semaphore
import Testing

@testable import PodHaven

@Suite("of Media services reset tests", .container, .timeLimit(.minutes(5)))
@MainActor struct MediaServicesResetTests {
  @DynamicInjected(\.alert) private var alert
  @DynamicInjected(\.fakeAudioSession) private var audioSession
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.fakeEpisodeAssetLoader) private var episodeAssetLoader
  @DynamicInjected(\.notifier) private var notifier
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.stateManager) private var stateManager

  private var avPlayer: FakeAVPlayer {
    Container.shared.avPlayer() as! FakeAVPlayer
  }
  private var mpRemoteCommandCenter: FakeMPRemoteCommandCenter {
    Container.shared.mpRemoteCommandCenter() as! FakeMPRemoteCommandCenter
  }

  init() async throws {
    stateManager.start()
    cacheManager.start()
  }

  // MARK: - Media Services Reset

  @Test("media services reset preserves OnDeck and waits for user to reload")
  func mediaServicesResetPreservesOnDeckAndWaitsForUserToReload() async throws {
    try await LogCapture.withSink { sink in
      PlayHelpers.setupCommandHandling()
      await playManager.start()
      let resumeTime = CMTime.seconds(123)
      let (podcastEpisode, queuedEpisode) = try await Create.twoPodcastEpisodes(
        Create.unsavedEpisode(currentTime: resumeTime)
      )
      await episodeAssetLoader.respond(
        to: podcastEpisode.episode.mediaURL,
        data: (true, .seconds(240))
      )

      try await queue.unshift(queuedEpisode.id)
      try await PlayHelpers.load(podcastEpisode)
      try await PlayHelpers.waitFor(resumeTime)
      try await PlayHelpers.pause()
      let initialAVPlayer = avPlayer
      initialAVPlayer.timeObservers.removeAll()
      initialAVPlayer.advanceTime(to: .zero)
      let initialConfigureCallCount = audioSession.configureCallCount
      let initialLoadCount = await episodeAssetLoader.responseCount(
        for: podcastEpisode.episode.mediaURL
      )
      let initialActivationCount = audioSession.activeCalls.filter(\.self).count
      let resetAt = Date(timeIntervalSince1970: 1_800_000_000)
      Container.shared.fakeDate().freeze(at: resetAt)

      notifier.continuation(for: AVAudioSession.mediaServicesWereResetNotification)
        .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))

      try await PlayHelpers.waitForConfigureCallCount(
        callCount: initialConfigureCallCount + 1
      )
      try await Wait.until(
        { await avPlayer != initialAVPlayer },
        { "Expected new AVPlayer to be created" }
      )
      try await PlayHelpers.waitForOnDeck(podcastEpisode)
      try await Wait.until(
        { @MainActor in alert.config?.title == "Audio Services Restarted" },
        { @MainActor in "Expected an audio-services reset explanation" }
      )
      #expect(sharedState.playbackStatus == .paused)
      try await PlayHelpers.waitForQueue([queuedEpisode])
      #expect(sharedState.currentEpisodeID == podcastEpisode.id)

      #expect(
        await episodeAssetLoader.responseCount(for: podcastEpisode.episode.mediaURL)
          == initialLoadCount
      )
      #expect(audioSession.activeCalls.filter(\.self).count == initialActivationCount)
      let preservedEpisode = try #require(try await repo.podcastEpisode(podcastEpisode.id))
      #expect(preservedEpisode.currentTime == resumeTime)
      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("event=mediaServicesResetHandled")
            }
        },
        { "Expected media-services reset telemetry" }
      )
      let telemetry = sink.captured()
        .filter {
          $0.level == .info
            && $0.message.contains("event=mediaServicesResetHandled")
            && $0.message.contains("outcome=awaitingUserAction")
            && $0.message.contains("resumeEpisodeID=\(podcastEpisode.id)")
        }
      #expect(telemetry.count == 1)

      Container.shared.fakeDate().freeze(at: resetAt.addingTimeInterval(2))
      await playManager.play()
      try await PlayHelpers.awaitStatus(.playing)
      try await PlayHelpers.waitFor(resumeTime)
      try await PlayHelpers.waitForQueue([queuedEpisode])
      #expect(
        await episodeAssetLoader.responseCount(for: podcastEpisode.episode.mediaURL)
          == initialLoadCount + 1
      )
      try await Wait.until(
        { await audioSession.activeCalls.filter(\.self).count == initialActivationCount + 1 },
        { "Expected user-initiated load to reactivate the audio session" }
      )
      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("event=mediaServicesRecoveryAssetLoad")
                && $0.message.contains("phase=completed")
            }
        },
        { "Expected media-services recovery asset-load telemetry" }
      )
      let assetLoadTelemetry = sink.captured()
        .filter {
          $0.level == .info
            && $0.message.contains("event=mediaServicesRecoveryAssetLoad")
            && $0.message.contains("episodeID=\(podcastEpisode.id)")
            && $0.message.contains("source=remote")
            && $0.message.contains("resetElapsedSeconds=2.0")
        }
      #expect(assetLoadTelemetry.count == 2)
      #expect(assetLoadTelemetry.contains { $0.message.contains("phase=started") })
      #expect(
        assetLoadTelemetry.contains {
          $0.message.contains("phase=completed")
            && $0.message.contains("outcome=succeeded")
            && $0.message.contains("durationSeconds=")
        }
      )
    }
  }

  @Test("toggle command reloads preserved episode after media services reset")
  func toggleCommandReloadsPreservedEpisodeAfterMediaServicesReset() async throws {
    PlayHelpers.setupCommandHandling()
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await PlayHelpers.load(podcastEpisode)
    try await PlayHelpers.pause()
    let initialAVPlayer = avPlayer
    let initialLoadCount = await episodeAssetLoader.responseCount(
      for: podcastEpisode.episode.mediaURL
    )

    notifier.continuation(for: AVAudioSession.mediaServicesWereResetNotification)
      .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))

    try await Wait.until(
      { await avPlayer != initialAVPlayer },
      { "Expected new AVPlayer to be created" }
    )
    try await PlayHelpers.waitForOnDeck(podcastEpisode)
    try await Wait.until(
      { @MainActor in alert.config?.title == "Audio Services Restarted" },
      { @MainActor in "Expected an audio-services reset explanation" }
    )
    #expect(sharedState.playbackStatus == .paused)
    try await PlayHelpers.waitForQueue([])

    mpRemoteCommandCenter.fireTogglePlayPause()

    try await Wait.until(
      {
        await episodeAssetLoader.responseCount(for: podcastEpisode.episode.mediaURL)
          == initialLoadCount + 1
      },
      { "Expected toggle playback to reload the recovery episode" }
    )
    try await PlayHelpers.waitFor(.playing)
    try await PlayHelpers.waitForOnDeck(podcastEpisode)
  }

  @Test("failed replacement preflight preserves interrupted recovery")
  func failedReplacementPreflightPreservesInterruptedRecovery() async throws {
    PlayHelpers.setupCommandHandling()
    await playManager.start()
    let (interruptedEpisode, replacementEpisode) = try await Create.twoPodcastEpisodes()

    try await PlayHelpers.load(interruptedEpisode)
    try await PlayHelpers.pause()
    let initialAVPlayer = avPlayer
    let initialLoadCount = await episodeAssetLoader.responseCount(
      for: interruptedEpisode.episode.mediaURL
    )

    notifier.continuation(for: AVAudioSession.mediaServicesWereResetNotification)
      .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))

    try await Wait.until(
      { await avPlayer != initialAVPlayer },
      { "Expected new AVPlayer to be created" }
    )
    try await PlayHelpers.waitForOnDeck(interruptedEpisode)
    try await Wait.until(
      { @MainActor in alert.config?.title == "Audio Services Restarted" },
      { @MainActor in "Expected an audio-services reset explanation" }
    )
    #expect(sharedState.playbackStatus == .paused)

    try await PlayHelpers.failingAudioSessionConfiguration {
      try await playManager.play(replacementEpisode)
    }

    try await PlayHelpers.waitForOnDeck(interruptedEpisode)
    #expect(sharedState.playbackStatus == .paused)
    try await PlayHelpers.waitForQueue([])

    try await playManager.play()?.valueUnlessCancelled()

    let recoveryLoadCount = await episodeAssetLoader.responseCount(
      for: interruptedEpisode.episode.mediaURL
    )
    try #require(recoveryLoadCount == initialLoadCount + 1)
    try await PlayHelpers.waitFor(.playing)
    try await PlayHelpers.waitForOnDeck(interruptedEpisode)
  }

  @Test("failed replacement media load preserves interrupted recovery")
  func failedReplacementMediaLoadPreservesInterruptedRecovery() async throws {
    PlayHelpers.setupCommandHandling()
    await playManager.start()
    let resumeTime = CMTime.seconds(123)
    let (interruptedEpisode, replacementEpisode) = try await Create.twoPodcastEpisodes(
      Create.unsavedEpisode(currentTime: resumeTime)
    )
    await episodeAssetLoader.respond(
      to: interruptedEpisode.episode.mediaURL,
      data: (true, .seconds(240))
    )

    try await PlayHelpers.load(interruptedEpisode)
    try await PlayHelpers.waitFor(resumeTime)
    try await PlayHelpers.pause()
    let initialAVPlayer = avPlayer
    let initialLoadCount = await episodeAssetLoader.responseCount(
      for: interruptedEpisode.episode.mediaURL
    )

    notifier.continuation(for: AVAudioSession.mediaServicesWereResetNotification)
      .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))

    try await Wait.until(
      { await avPlayer != initialAVPlayer },
      { "Expected new AVPlayer to be created" }
    )
    try await PlayHelpers.waitForOnDeck(interruptedEpisode)
    try await Wait.until(
      { @MainActor in alert.config?.title == "Audio Services Restarted" },
      { @MainActor in "Expected an audio-services reset explanation" }
    )
    #expect(sharedState.playbackStatus == .paused)

    await episodeAssetLoader.respond(
      to: replacementEpisode.episode.mediaURL,
      error: TestError.assetLoadFailure(replacementEpisode)
    )
    await #expect(throws: (any Error).self) {
      try await playManager.play(replacementEpisode)
    }

    try #require(sharedState.onDeck?.id == interruptedEpisode.id)
    #expect(sharedState.currentEpisodeID == interruptedEpisode.id)
    try await PlayHelpers.waitFor(resumeTime)
    #expect(sharedState.playbackStatus == .paused)
    try await PlayHelpers.waitForQueue([replacementEpisode])

    await playManager.play()

    try await PlayHelpers.waitFor(.playing)
    try await PlayHelpers.waitForOnDeck(interruptedEpisode)
    try await PlayHelpers.waitFor(resumeTime)
    try await PlayHelpers.waitForQueue([replacementEpisode])
    #expect(
      await episodeAssetLoader.responseCount(for: interruptedEpisode.episode.mediaURL)
        == initialLoadCount + 1
    )
  }

  @Test("failed user recovery keeps the interrupted episode OnDeck")
  func failedUserRecoveryKeepsInterruptedEpisodeOnDeck() async throws {
    PlayHelpers.setupCommandHandling()
    await playManager.start()
    let resumeTime = CMTime.seconds(123)
    let podcastEpisode = try await Create.podcastEpisode(
      Create.unsavedEpisode(currentTime: resumeTime)
    )
    await episodeAssetLoader.respond(
      to: podcastEpisode.episode.mediaURL,
      data: (true, .seconds(240))
    )

    try await PlayHelpers.load(podcastEpisode)
    try await PlayHelpers.waitFor(resumeTime)
    try await PlayHelpers.pause()
    let initialAVPlayer = avPlayer
    let initialLoadCount = await episodeAssetLoader.responseCount(
      for: podcastEpisode.episode.mediaURL
    )

    notifier.continuation(for: AVAudioSession.mediaServicesWereResetNotification)
      .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))

    try await Wait.until(
      { await avPlayer != initialAVPlayer },
      { "Expected new AVPlayer to be created" }
    )
    try await PlayHelpers.waitForOnDeck(podcastEpisode)
    try await Wait.until(
      { @MainActor in alert.config?.title == "Audio Services Restarted" },
      { @MainActor in "Expected an audio-services reset explanation" }
    )
    #expect(sharedState.playbackStatus == .paused)
    try await PlayHelpers.waitForQueue([])

    await episodeAssetLoader.respond(
      to: podcastEpisode.episode.mediaURL,
      error: TestError.assetLoadFailure(podcastEpisode)
    )
    try await playManager.play()?.valueUnlessCancelled()

    try await PlayHelpers.waitForOnDeck(podcastEpisode)
    try await PlayHelpers.waitFor(resumeTime)
    #expect(sharedState.playbackStatus == .paused)
    try await PlayHelpers.waitForQueue([])
    #expect(sharedState.currentEpisodeID == podcastEpisode.id)
    #expect(
      await episodeAssetLoader.responseCount(for: podcastEpisode.episode.mediaURL)
        == initialLoadCount + 1
    )
    try await Wait.until(
      { @MainActor in alert.config?.title == "Error" },
      { @MainActor in "Expected an alert after the failed recovery load" }
    )

    await episodeAssetLoader.respond(
      to: podcastEpisode.episode.mediaURL,
      data: (true, .seconds(240))
    )
    await playManager.play()

    try await PlayHelpers.waitFor(.playing)
    try await PlayHelpers.waitForOnDeck(podcastEpisode)
    try await PlayHelpers.waitFor(resumeTime)
    try await PlayHelpers.waitForQueue([])
    #expect(
      await episodeAssetLoader.responseCount(for: podcastEpisode.episode.mediaURL)
        == initialLoadCount + 2
    )
  }

  @Test("recovery play stops when the interrupted episode was deleted")
  func recoveryPlayStopsWhenInterruptedEpisodeWasDeleted() async throws {
    PlayHelpers.setupCommandHandling()
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await PlayHelpers.load(podcastEpisode)
    try await PlayHelpers.pause()
    let initialAVPlayer = avPlayer

    notifier.continuation(for: AVAudioSession.mediaServicesWereResetNotification)
      .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))

    try await Wait.until(
      { await avPlayer != initialAVPlayer },
      { "Expected new AVPlayer to be created" }
    )
    try await Wait.until(
      { @MainActor in alert.config?.title == "Audio Services Restarted" },
      { @MainActor in "Expected an audio-services reset explanation" }
    )
    #expect(sharedState.playbackStatus == .paused)

    _ = try await Container.shared.appDB().writer
      .write { db in
        try Episode.withIDs([podcastEpisode.id]).deleteAll(db)
      }
    try await playManager.play()?.valueUnlessCancelled()

    #expect(sharedState.onDeck == nil)
    #expect(sharedState.currentEpisodeID == nil)
    #expect(sharedState.playbackStatus == .stopped)
  }

  @Test("media services reset rebuilds without prompting when no episode exists")
  func mediaServicesResetRebuildsWithoutPromptingWhenNoEpisodeExists() async throws {
    try await LogCapture.withSink { sink in
      PlayHelpers.setupCommandHandling()
      await playManager.start()
      let initialAVPlayer = avPlayer
      let initialCallCount = audioSession.configureCallCount
      #expect(sharedState.onDeck == nil)
      #expect(sharedState.playbackStatus == .stopped)

      notifier.continuation(for: AVAudioSession.mediaServicesWereResetNotification)
        .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))

      try await PlayHelpers.waitForConfigureCallCount(callCount: initialCallCount + 1)
      try await Wait.until(
        { await avPlayer != initialAVPlayer },
        { "Expected new AVPlayer to be created" }
      )
      #expect(sharedState.onDeck == nil)
      #expect(sharedState.playbackStatus == .stopped)
      #expect(alert.config == nil)
      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("event=mediaServicesResetHandled")
            }
        },
        { "Expected media-services reset telemetry" }
      )
      let telemetry = sink.captured()
        .filter {
          $0.level == .info
            && $0.message.contains("event=mediaServicesResetHandled")
            && $0.message.contains("outcome=noEpisode")
        }
      #expect(telemetry.count == 1)
    }
  }

  @Test("media services reset preserves OnDeck when audio configuration fails")
  func mediaServicesResetPreservesOnDeckWhenAudioConfigurationFails() async throws {
    try await LogCapture.withSink { sink in
      PlayHelpers.setupCommandHandling()
      await playManager.start()
      let podcastEpisode = try await Create.podcastEpisode()

      try await PlayHelpers.load(podcastEpisode)
      try await PlayHelpers.pause()
      let initialAVPlayer = avPlayer
      let initialActivationCount = audioSession.activeCalls.filter(\.self).count

      PlayHelpers.failAudioSessionConfiguration()

      notifier.continuation(for: AVAudioSession.mediaServicesWereResetNotification)
        .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))
      try await PlayHelpers.advanceAudioSessionRetryBackoff()

      try await Wait.until(
        { await avPlayer != initialAVPlayer },
        { "Expected new AVPlayer to be created" }
      )
      try await Wait.until(
        { @MainActor in alert.config?.title == "Couldn't start audio playback" },
        { @MainActor in "Expected alert after failed audio session reconfiguration" }
      )
      try await PlayHelpers.waitForOnDeck(podcastEpisode)
      #expect(sharedState.playbackStatus == .paused)
      try await PlayHelpers.waitForQueue([])
      #expect(sharedState.currentEpisodeID == podcastEpisode.id)
      #expect(audioSession.activeCalls.filter(\.self).count == initialActivationCount)
      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("event=mediaServicesResetHandled")
            }
        },
        { "Expected media-services reset telemetry" }
      )
      let telemetry = sink.captured()
        .filter {
          $0.level == .warning
            && $0.message.contains("event=mediaServicesResetHandled")
            && $0.message.contains("outcome=configurationFailed")
            && $0.message.contains("resumeEpisodeID=\(podcastEpisode.id)")
        }
      #expect(telemetry.count == 1)
    }
  }

  @Test("media services reset does not prompt when only a queued episode exists")
  func mediaServicesResetDoesNotPromptWhenOnlyQueuedEpisodeExists() async throws {
    try await LogCapture.withSink { sink in
      PlayHelpers.setupCommandHandling()
      await playManager.start()
      let podcastEpisode = try await Create.podcastEpisode()
      let initialAVPlayer = avPlayer
      let initialCallCount = audioSession.configureCallCount
      let initialLoadCount = await episodeAssetLoader.responseCount(
        for: podcastEpisode.episode.mediaURL
      )

      try await queue.unshift(podcastEpisode.id)
      #expect(sharedState.onDeck == nil)

      notifier.continuation(for: AVAudioSession.mediaServicesWereResetNotification)
        .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))
      try await PlayHelpers.waitForConfigureCallCount(callCount: initialCallCount + 1)
      try await Wait.until(
        { await avPlayer != initialAVPlayer },
        { "Expected new AVPlayer to be created" }
      )
      try await PlayHelpers.waitForQueue([podcastEpisode])
      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("event=mediaServicesResetHandled")
                && $0.message.contains("outcome=queueStateUnknown")
            }
        },
        { "Expected idle media-services reset telemetry" }
      )

      #expect(sharedState.onDeck == nil)
      #expect(sharedState.playbackStatus == .stopped)
      #expect(alert.config == nil)
      #expect(
        await episodeAssetLoader.responseCount(for: podcastEpisode.episode.mediaURL)
          == initialLoadCount
      )
      #expect(audioSession.activeCalls.filter(\.self).isEmpty)
    }
  }

  @Test("media services reset marks a prior item failure as ambiguous queue state")
  func mediaServicesResetMarksPriorItemFailureAsAmbiguousQueueState() async throws {
    try await LogCapture.withSink { sink in
      PlayHelpers.setupCommandHandling()
      await playManager.start()
      let podcastEpisode = try await Create.podcastEpisode()

      try await PlayHelpers.load(podcastEpisode)
      try await PlayHelpers.pause()
      let initialAVPlayer = avPlayer
      let currentItem = try #require(initialAVPlayer.current as? FakeAVPlayerItem)
      await episodeAssetLoader.respond(
        to: podcastEpisode.episode.mediaURL,
        error: TestError.simulatedFailure
      )

      currentItem.setStatus(.failed)
      try await Wait.until(
        { await alert.config != nil },
        { "Expected a playback failure alert" }
      )
      try await PlayHelpers.waitForOnDeck(nil)
      try await PlayHelpers.waitFor(.stopped)
      try await PlayHelpers.waitForQueue([podcastEpisode])
      alert.config = nil
      let initialLoadCount = await episodeAssetLoader.responseCount(
        for: podcastEpisode.episode.mediaURL
      )
      let initialActivationCount = audioSession.activeCalls.filter(\.self).count

      let initialConfigureCallCount = audioSession.configureCallCount
      notifier.continuation(for: AVAudioSession.mediaServicesWereResetNotification)
        .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))

      try await PlayHelpers.waitForConfigureCallCount(
        callCount: initialConfigureCallCount + 1
      )
      try await Wait.until(
        { await avPlayer != initialAVPlayer },
        { "Expected new AVPlayer to be created" }
      )
      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("event=mediaServicesResetHandled")
            }
        },
        { "Expected media-services reset telemetry" }
      )
      let telemetry = sink.captured()
        .filter {
          $0.level == .warning
            && $0.message.contains("event=mediaServicesResetHandled")
            && $0.message.contains("outcome=queueStateUnknown")
            && $0.message.contains("interruptedEpisodeID=nil")
            && $0.message.contains("resumeEpisodeID=\(podcastEpisode.id)")
        }
      #expect(telemetry.count == 1)

      try await PlayHelpers.waitForQueue([podcastEpisode])
      #expect(sharedState.onDeck == nil)
      #expect(sharedState.playbackStatus == .stopped)
      #expect(alert.config == nil)
      #expect(
        await episodeAssetLoader.responseCount(for: podcastEpisode.episode.mediaURL)
          == initialLoadCount
      )
      #expect(audioSession.activeCalls.filter(\.self).count == initialActivationCount)
    }
  }

  @Test("media services item failure preserves playback for a repeated reset")
  func mediaServicesItemFailurePreservesPlaybackForRepeatedReset() async throws {
    try await LogCapture.withSink { sink in
      PlayHelpers.setupCommandHandling()
      await playManager.start()
      let podcastEpisode = try await Create.podcastEpisode()

      try await PlayHelpers.load(podcastEpisode)
      try await PlayHelpers.pause()
      let initialAVPlayer = avPlayer
      let currentItem = try #require(initialAVPlayer.current as? FakeAVPlayerItem)
      currentItem.setStatus(
        .failed,
        error: NSError(
          domain: AVFoundationErrorDomain,
          code: AVError.Code.mediaServicesWereReset.rawValue
        )
      )

      try await Wait.until(
        { @MainActor in
          sharedState.onDeck == nil
            || sink.captured()
              .contains {
                $0.message.contains("event=mediaServicesResetItemFailure")
              }
        },
        { @MainActor in "Expected the media-services item failure to be handled" }
      )
      let itemFailure = try #require(
        sink.captured()
          .first {
            $0.message.contains("event=mediaServicesResetItemFailure")
          }
      )
      #expect(itemFailure.level == .info)
      #expect(sharedState.onDeck?.id == podcastEpisode.id)
      #expect(sharedState.currentEpisodeID == podcastEpisode.id)

      notifier.continuation(for: AVAudioSession.mediaServicesWereResetNotification)
        .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))

      try await Wait.until(
        { await avPlayer != initialAVPlayer },
        { "Expected new AVPlayer to be created" }
      )
      try await PlayHelpers.waitForOnDeck(podcastEpisode)
      try await Wait.until(
        { @MainActor in alert.config?.title == "Audio Services Restarted" },
        { @MainActor in "Expected an audio-services reset explanation" }
      )
      #expect(sharedState.playbackStatus == .paused)
      try await PlayHelpers.waitForQueue([])
    }
  }

  @Test("media services reset treats an old load failure as debug context")
  func mediaServicesResetTreatsOldLoadFailureAsDebugContext() async throws {
    try await LogCapture.withSink { sink in
      PlayHelpers.setupCommandHandling()
      await playManager.start()
      let podcastEpisode = try await Create.podcastEpisode()

      await episodeAssetLoader.respond(
        to: podcastEpisode.episode.mediaURL,
        error: TestError.assetLoadFailure(podcastEpisode)
      )
      await #expect(throws: (any Error).self) {
        try await playManager.load(podcastEpisode)
      }

      notifier.continuation(for: AVAudioSession.mediaServicesWereResetNotification)
        .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))

      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("event=mediaServicesResetHandled")
            }
        },
        { "Expected media-services reset telemetry" }
      )
      let settledLoadLogs = sink.captured()
        .filter {
          $0.message.contains("cancelLoadForMediaServicesReset: load task settled")
        }
      #expect(settledLoadLogs.map(\.level) == [.debug])
    }
  }

  @Test("media services reset cancels an in-flight load before rebuilding")
  func mediaServicesResetCancelsInFlightLoadBeforeRebuilding() async throws {
    PlayHelpers.setupCommandHandling()
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()
    let loadStarted = AsyncSemaphore(value: 0)
    let finishLoading = AsyncSemaphore(value: 0)
    await episodeAssetLoader.respond(to: podcastEpisode.episode.mediaURL) { _ in
      loadStarted.signal()
      try await finishLoading.waitUnlessCancelled()
      return (true, .seconds(60))
    }

    let loadAndPlayTask = Task {
      try await playManager.load(podcastEpisode)
      await playManager.play()
    }
    defer {
      loadAndPlayTask.cancel()
      finishLoading.signal()
    }

    try await loadStarted.waitUnlessCancelled()
    let initialAVPlayer = avPlayer
    let configureCallCount = audioSession.configureCallCount

    notifier.continuation(for: AVAudioSession.mediaServicesWereResetNotification)
      .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))

    try await Wait.until(
      { await avPlayer != initialAVPlayer },
      { "Expected new AVPlayer to be created" }
    )
    try await PlayHelpers.waitForConfigureCallCount(atLeast: configureCallCount + 1)
    finishLoading.signal()

    await #expect(throws: CancellationError.self) {
      try await loadAndPlayTask.value
    }
    try await PlayHelpers.waitForOnDeck(nil)
    try await PlayHelpers.waitFor(.stopped)
    try await PlayHelpers.waitForQueue([podcastEpisode])
    try await PlayHelpers.waitForNoCurrentItem()
    try await Wait.until(
      { @MainActor in alert.config?.title == "Audio Services Restarted" },
      { @MainActor in "Expected an audio-services reset explanation" }
    )
  }

  @Test("repeated reset during a recovery load keeps the interrupted episode OnDeck")
  func repeatedResetDuringRecoveryLoadKeepsInterruptedEpisodeOnDeck() async throws {
    try await LogCapture.withSink { sink in
      PlayHelpers.setupCommandHandling()
      await playManager.start()
      let (podcastEpisode, queuedEpisode) = try await Create.twoPodcastEpisodes()

      try await queue.unshift(queuedEpisode.id)
      try await PlayHelpers.load(podcastEpisode)
      try await PlayHelpers.pause()
      let initialAVPlayer = avPlayer

      notifier.continuation(for: AVAudioSession.mediaServicesWereResetNotification)
        .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))

      try await Wait.until(
        { await avPlayer != initialAVPlayer },
        { "Expected new AVPlayer to be created" }
      )
      try await Wait.until(
        { @MainActor in alert.config?.title == "Audio Services Restarted" },
        { @MainActor in "Expected an audio-services reset explanation" }
      )
      #expect(sharedState.playbackStatus == .paused)
      try await PlayHelpers.waitForQueue([queuedEpisode])

      let loadStarted = AsyncSemaphore(value: 0)
      let finishLoading = AsyncSemaphore(value: 0)
      await episodeAssetLoader.respond(to: podcastEpisode.episode.mediaURL) { _ in
        loadStarted.signal()
        try await finishLoading.waitUnlessCancelled()
        return (true, .seconds(60))
      }
      let recoveryTask = Task { await playManager.play()?.value }
      defer {
        recoveryTask.cancel()
        finishLoading.signal()
      }
      try await loadStarted.waitUnlessCancelled()
      let recoveryAVPlayer = avPlayer

      notifier.continuation(for: AVAudioSession.mediaServicesWereResetNotification)
        .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))

      try await Wait.until(
        { await avPlayer != recoveryAVPlayer },
        { "Expected a second new AVPlayer to be created" }
      )
      finishLoading.signal()
      try await recoveryTask.valueUnlessCancelled()
      try await Wait.until(
        {
          sink.captured()
            .filter { $0.message.contains("event=mediaServicesResetHandled") }
            .count == 2
        },
        { "Expected the repeated reset to be handled" }
      )

      try await PlayHelpers.waitForOnDeck(podcastEpisode)
      #expect(sharedState.playbackStatus == .paused)
      try await PlayHelpers.waitForQueue([queuedEpisode])
    }
  }

  @Test("media services reset disposes invalid player without requeueing OnDeck")
  func mediaServicesResetDisposesInvalidPlayerWithoutRequeueingOnDeck() async throws {
    PlayHelpers.setupCommandHandling()
    await playManager.start()
    let resumeTime = CMTime.seconds(123)
    let podcastEpisode = try await Create.podcastEpisode(
      Create.unsavedEpisode(currentTime: resumeTime)
    )
    await episodeAssetLoader.respond(
      to: podcastEpisode.episode.mediaURL,
      data: (true, .seconds(240))
    )

    try await PlayHelpers.load(podcastEpisode)
    try await PlayHelpers.waitFor(resumeTime)
    try await PlayHelpers.pause()
    let initialAVPlayer = avPlayer

    notifier.continuation(for: AVAudioSession.mediaServicesWereResetNotification)
      .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))

    try await Wait.until(
      { await avPlayer != initialAVPlayer },
      { "Expected new AVPlayer to be created" }
    )
    try await Wait.until(
      { @MainActor in alert.config?.title == "Audio Services Restarted" },
      { @MainActor in "Expected an audio-services reset explanation" }
    )
    #expect(initialAVPlayer.current == nil)
    #expect(initialAVPlayer.timeObservers.isEmpty)
    try await PlayHelpers.waitForQueue([])
    try await PlayHelpers.waitForOnDeck(podcastEpisode)
    #expect(sharedState.playbackStatus == .paused)
    #expect(sharedState.currentEpisodeID == podcastEpisode.id)
    let preservedEpisode = try #require(try await repo.podcastEpisode(podcastEpisode.id))
    #expect(preservedEpisode.currentTime == resumeTime)
  }
}

@Suite("of cold-launch media services reset tests", .container)
@MainActor struct MediaServicesResetColdLaunchTests {
  @Test("media services reset preserves persisted identity before restoration")
  func mediaServicesResetPreservesPersistedIdentityBeforeRestoration() async throws {
    try await LogCapture.withSink { sink in
      let podcastEpisode = try await Create.podcastEpisode(
        Create.unsavedEpisode(currentTime: .seconds(123))
      )
      podcastEpisode.id.store(
        to: Container.shared.standardDefaults(),
        forKey: "currentEpisodeID"
      )

      let sharedState = Container.shared.sharedState()
      let queue = Container.shared.queue()
      let audioSession = Container.shared.fakeAudioSession()
      let episodeAssetLoader = Container.shared.fakeEpisodeAssetLoader()
      let alert = Container.shared.alert()
      let initialAVPlayer = Container.shared.avPlayer() as! FakeAVPlayer
      let initialConfigureCallCount = audioSession.configureCallCount

      PlayHelpers.setupCommandHandling()
      #expect(sharedState.currentEpisodeID == podcastEpisode.id)
      #expect(sharedState.onDeck == nil)

      Container.shared.notifier()
        .continuation(for: AVAudioSession.mediaServicesWereResetNotification)
        .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))

      try await PlayHelpers.waitForConfigureCallCount(
        callCount: initialConfigureCallCount + 1
      )
      try await Wait.until(
        { @MainActor in Container.shared.avPlayer() as! FakeAVPlayer != initialAVPlayer },
        { "Expected new AVPlayer to be created" }
      )
      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("event=mediaServicesResetHandled")
            }
        },
        { "Expected media-services reset telemetry" }
      )

      let queuedEpisode = try await queue.nextEpisode
      #expect(queuedEpisode?.id == podcastEpisode.id)
      #expect(sharedState.currentEpisodeID == podcastEpisode.id)
      #expect(sharedState.onDeck == nil)
      #expect(
        await episodeAssetLoader.responseCount(for: podcastEpisode.episode.mediaURL) == 0
      )
      #expect(audioSession.activeCalls.filter(\.self).isEmpty)
      try await Wait.until(
        { @MainActor in alert.config?.title == "Audio Services Restarted" },
        { @MainActor in "Expected an audio-services reset explanation" }
      )
    }
  }
}
