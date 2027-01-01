// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of widget route-change playback recovery", .container, .timeLimit(.minutes(5)))
@MainActor struct RouteChangeRecoveryTests {
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.notifier) private var notifier
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.stateManager) private var stateManager

  private var avPlayer: FakeAVPlayer {
    guard let avPlayer = Container.shared.avPlayer() as? FakeAVPlayer else {
      Assert.fatal("Expected FakeAVPlayer")
    }
    return avPlayer
  }
  private var sleeper: FakeSleeper {
    guard let sleeper = Container.shared.sleeper() as? FakeSleeper else {
      Assert.fatal("Expected FakeSleeper")
    }
    return sleeper
  }
  private var widgetState: WidgetState { Container.shared.widgetState() }

  init() {
    stateManager.start()
    cacheManager.start()
  }

  @Test("a cached widget resume recovers while buffer evaluation remains waiting")
  func cachedWidgetResumeRecoversWhileWaiting() async throws {
    try await LogCapture.withSink { sink in
      try await startWidgetPlayback(cached: true)
      try await sendRouteChangeAndWaitForConsumption(sink)
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      try await waitForWidgetStatus(.waiting)

      try await sleeper.waitForSleepRequests(for: .seconds(1))
      await sleeper.advanceTime(by: .seconds(1))

      try await PlayHelpers.waitFor(.playing)
      try await waitForWidgetStatus(.playing)
      #expect(avPlayer.playCallCount == 2)
      try await Wait.until(
        {
          sink.captured()
            .count {
              $0.message.contains("event=widgetRouteRecoveryAttempt")
            } == 1
        },
        { "Expected one recovery attempt while AVPlayer remained waiting" }
      )
    }
  }

  @Test(
    "a pause before the recovery handles buffer evaluation still schedules the retry",
    arguments: [false, true]
  )
  func pauseBeforeWaitingIsHandledRecovers(hasRecentRouteChange: Bool) async throws {
    try await LogCapture.withSink { sink in
      try await startWidgetPlayback(cached: true)
      if hasRecentRouteChange { try await sendRouteChangeAndWaitForConsumption(sink) }
      // With no suspension between them, both statuses reach the stream before
      // the recovery handles the first.
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      avPlayer.pause()
      try await PlayHelpers.waitFor(.paused)
      try await sleeper.waitForSleepRequests(for: .seconds(1))
      await sleeper.advanceTime(by: .seconds(1))

      try await PlayHelpers.waitFor(.playing)
      try await waitForWidgetStatus(.playing)
      #expect(avPlayer.playCallCount == 2)
      #expect(
        sink.captured().count { $0.message.contains("event=widgetRouteRecoveryAttempt") } == 1
      )
    }
  }

  @Test("progress before the waiting deadline cancels route recovery", arguments: [false, true])
  func progressBeforeWaitingDeadlineCancelsRecovery(hasRecentRouteChange: Bool) async throws {
    try await LogCapture.withSink { sink in
      try await startWidgetPlayback(cached: true)
      if hasRecentRouteChange { try await sendRouteChangeAndWaitForConsumption(sink) }
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      try await sleeper.waitForSleepRequests(for: .seconds(1))

      avPlayer.resumePlayback()
      try await PlayHelpers.waitFor(.playing)
      avPlayer.advanceTime(to: .seconds(1))
      try await PlayHelpers.waitFor(.seconds(1))
      await sleeper.advanceTime(by: .seconds(1))
      await Task.yield()

      #expect(avPlayer.playCallCount == 1)
      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("event=widgetRouteRecoveryCancelled reason=timeAdvanced")
            }
        },
        { "Expected progress to cancel the waiting recovery deadline" }
      )
    }
  }

  @Test("a cached widget resume recovers once after a route-change stall")
  func cachedWidgetResumeRecoversOnce() async throws {
    try await LogCapture.withSink { sink in
      try await startWidgetPlayback(cached: true)
      #expect(avPlayer.playCallCount == 1)

      try await sendRouteChangeAndWaitForConsumption(sink)
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      try await waitForWidgetStatus(.waiting)

      avPlayer.pause()
      try await PlayHelpers.waitFor(.paused)
      try await sleeper.waitForSleepRequests(for: .seconds(1))
      await sleeper.advanceTime(by: .seconds(1))

      try await PlayHelpers.waitFor(.playing)
      try await waitForWidgetStatus(.playing)
      avPlayer.advanceTime(to: .seconds(1))
      try await PlayHelpers.waitFor(.seconds(1))
      #expect(avPlayer.playCallCount == 2)

      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      avPlayer.pause()
      try await PlayHelpers.waitFor(.paused)
      await sleeper.advanceTime(by: .seconds(20))
      await Task.yield()

      #expect(avPlayer.playCallCount == 2)
      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("event=widgetRouteRecoverySucceeded")
            }
        },
        { "Expected a successful route recovery diagnostic" }
      )
      let captured = sink.captured()
      #expect(
        captured.contains {
          $0.message.contains("event=playPauseIntent requestedPlaying=true")
            && $0.message.contains("appState=")
        }
      )
      #expect(
        captured.contains {
          $0.message.contains("event=playRequest")
            && $0.message.contains("origin=widget")
            && $0.message.contains("playerGeneration=")
            && $0.message.contains("itemStatus=")
            && $0.message.contains("cached=true")
            && $0.message.contains("routeOutputs=")
        }
      )
      #expect(
        captured.contains {
          $0.message.contains("event=playerTimeControlStatus")
            && $0.message.contains("status=waiting")
            && $0.message.contains("waitingReason=")
        }
      )
      #expect(
        captured.count {
          $0.message.contains("event=widgetRouteRecoveryAttempt")
        } == 1
      )
    }
  }

  @Test("route churn does not postpone an already scheduled retry", arguments: [false, true])
  func routeChurnDoesNotPostponeRetry(withinAssociationWindow: Bool) async throws {
    try await LogCapture.withSink { sink in
      let requestedAt = Date(timeIntervalSince1970: 1_000)
      let associationWindow = await playManager.routeChangeAssociationWindow
      Container.shared.fakeDate().freeze(at: requestedAt)
      try await startWidgetPlayback(cached: true)

      try await sendRouteChangeAndWaitForConsumption(sink)
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      avPlayer.pause()
      try await PlayHelpers.waitFor(.paused)
      try await sleeper.waitForSleepRequests(for: .seconds(1))

      await sleeper.advanceTime(by: .milliseconds(500))
      Container.shared.fakeDate()
        .freeze(
          at: requestedAt.addingTimeInterval(withinAssociationWindow ? 0.5 : associationWindow + 1)
        )
      await playManager.recordAudioRouteChange(
        reason: .newDeviceAvailable,
        previousOutputs: [],
        currentOutputs: []
      )
      await sleeper.advanceTime(by: .milliseconds(500))

      try await PlayHelpers.waitFor(.playing)
      #expect(avPlayer.playCallCount == 2)
    }
  }

  @Test("a newer user pause cancels scheduled route recovery", arguments: [false, true])
  func newerPauseCancelsRecovery(hasRecentRouteChange: Bool) async throws {
    try await LogCapture.withSink { sink in
      try await startWidgetPlayback(cached: true)
      if hasRecentRouteChange { try await sendRouteChangeAndWaitForConsumption(sink) }
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      try await sleeper.waitForSleepRequests(for: .seconds(1))

      await playManager.pause()
      try await PlayHelpers.waitFor(.paused)
      try await waitForWidgetStatus(.paused)
      await sleeper.advanceTime(by: .seconds(1))
      await Task.yield()

      #expect(avPlayer.playCallCount == 1)
      #expect(sharedState.playbackStatus == .paused)
      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("event=widgetRouteRecoveryCancelled reason=userPause")
            }
        },
        { "Expected the newer pause to cancel route recovery" }
      )
    }
  }

  @Test("a newer user play cancels waiting route recovery", arguments: [false, true])
  func newerPlayCancelsRecovery(hasRecentRouteChange: Bool) async throws {
    try await LogCapture.withSink { sink in
      try await startWidgetPlayback(cached: true)
      if hasRecentRouteChange { try await sendRouteChangeAndWaitForConsumption(sink) }
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      try await sleeper.waitForSleepRequests(for: .seconds(1))

      await playManager.play()
      try await PlayHelpers.waitFor(.playing)
      await sleeper.advanceTime(by: .seconds(1))
      await Task.yield()

      #expect(avPlayer.playCallCount == 2)
      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("event=widgetRouteRecoveryCancelled reason=newPlay")
            }
        },
        { "Expected the newer play to cancel route recovery" }
      )
    }
  }

  @Test(
    "a replacement load cancels recovery owned by the retired player",
    arguments: [false, true]
  )
  func replacementLoadCancelsRecovery(hasRecentRouteChange: Bool) async throws {
    try await LogCapture.withSink { sink in
      try await startWidgetPlayback(cached: true)
      if hasRecentRouteChange { try await sendRouteChangeAndWaitForConsumption(sink) }
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      try await sleeper.waitForSleepRequests(for: .seconds(1))

      let replacement = try await Create.podcastEpisode()
      #expect(try await playManager.load(replacement))
      await sleeper.advanceTime(by: .seconds(1))
      await Task.yield()

      #expect(sharedState.onDeck?.id == replacement.id)
      #expect(avPlayer.playCallCount == 1)
      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("event=widgetRouteRecoveryCancelled reason=newLoad")
            }
        },
        { "Expected the replacement load to cancel route recovery" }
      )
    }
  }

  @Test(
    "a new player generation cancels recovery owned by the retired player",
    arguments: [false, true]
  )
  func sameEpisodeReloadCancelsRecovery(hasRecentRouteChange: Bool) async throws {
    try await LogCapture.withSink { sink in
      let episode = try await startWidgetPlayback(cached: true)
      if hasRecentRouteChange { try await sendRouteChangeAndWaitForConsumption(sink) }
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      try await sleeper.waitForSleepRequests(for: .seconds(1))

      let reloadedEpisode = try await Container.shared.podAVPlayer().load(episode)
      withExtendedLifetime(reloadedEpisode) {}
      await sleeper.advanceTime(by: .seconds(1))

      #expect(sharedState.onDeck?.id == episode.id)
      #expect(avPlayer.playCallCount == 1)
      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains(
                "event=widgetRouteRecoveryCancelled reason=retryOwnershipChanged"
              )
            }
        },
        { "Expected the player replacement to cancel route recovery" }
      )
    }
  }

  @Test("cached widget buffering recovers without a recent route change", arguments: [false, true])
  func cachedBufferingWithoutRecentRouteChangeRecovers(hasOldRouteChange: Bool) async throws {
    try await LogCapture.withSink { sink in
      let requestedAt = Date(timeIntervalSince1970: 1_000)
      if hasOldRouteChange {
        Container.shared.fakeDate().freeze(at: requestedAt.addingTimeInterval(-600))
        await playManager.recordAudioRouteChange(
          reason: .newDeviceAvailable,
          previousOutputs: [],
          currentOutputs: [AVAudioSession.Port.bluetoothA2DP.rawValue]
        )
      }
      Container.shared.fakeDate().freeze(at: requestedAt)
      try await startWidgetPlayback(cached: true)
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      try await waitForWidgetStatus(.waiting)
      try await sleeper.waitForSleepRequests(for: .seconds(1))
      await sleeper.advanceTime(by: .seconds(1))

      try await PlayHelpers.waitFor(.playing)
      try await waitForWidgetStatus(.playing)
      #expect(avPlayer.playCallCount == 2)
      let routeAge = hasOldRouteChange ? "600.0" : "none"
      #expect(
        sink.captured()
          .contains {
            $0.message.contains("event=playRequest")
              && $0.message.contains("routeAgeSeconds=\(routeAge)")
          }
      )
      #expect(
        sink.captured().count { $0.message.contains("event=widgetRouteRecoveryAttempt") } == 1
      )
    }
  }

  @Test("a widget play during a cached load recovers buffering after the load")
  func widgetPlayDuringCachedLoadRecoversBuffering() async throws {
    try await LogCapture.withSink { sink in
      let podcastEpisode = try await Create.podcastEpisode(
        Create.unsavedEpisode(cachedFilename: "widget-route-recovery.mp3")
      )
      PlayHelpers.failAudioSessionConfiguration()
      let loading = Task { try await playManager.load(podcastEpisode) }
      defer { loading.cancel() }
      try await PlayHelpers.waitForFailedAudioSessionConfigurationAttempt()

      let result = try await PlayPauseIntent(playing: true).perform()
      withExtendedLifetime(result) {}
      try await PlayHelpers.recoverAudioSessionConfiguration()
      #expect(try await loading.valueUnlessCancelled())
      try await PlayHelpers.waitFor(.playing)

      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      try await sleeper.waitForSleepRequests(for: .seconds(1))
      await sleeper.advanceTime(by: .seconds(1))

      try await PlayHelpers.waitFor(.playing)
      #expect(avPlayer.playCallCount == 2)
      #expect(
        sink.captured().count { $0.message.contains("event=widgetRouteRecoveryAttempt") } == 1
      )
    }
  }

  @Test(
    "playing then paused without progress preserves the original recovery deadline",
    arguments: [false, true]
  )
  func transientPlayingBeforeRetryStillRecovers(hasRecentRouteChange: Bool) async throws {
    try await LogCapture.withSink { sink in
      try await startWidgetPlayback(cached: true)
      if hasRecentRouteChange { try await sendRouteChangeAndWaitForConsumption(sink) }
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      try await sleeper.waitForSleepRequests(for: .seconds(1))
      await sleeper.advanceTime(by: .milliseconds(500))

      avPlayer.resumePlayback()
      try await PlayHelpers.waitFor(.playing)
      avPlayer.pause()
      try await PlayHelpers.waitFor(.paused)
      await sleeper.advanceTime(by: .milliseconds(500))

      try await PlayHelpers.waitFor(.playing)
      #expect(avPlayer.playCallCount == 2)
      #expect(
        sink.captured().count { $0.message.contains("event=widgetRouteRecoveryAttempt") } == 1
      )
    }
  }

  @Test("playing without progress at the deadline still receives one retry")
  func playingWithoutProgressAtDeadlineRecovers() async throws {
    try await LogCapture.withSink { sink in
      try await startWidgetPlayback(cached: true)
      try await sendRouteChangeAndWaitForConsumption(sink)
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      try await sleeper.waitForSleepRequests(for: .seconds(1))
      avPlayer.resumePlayback()
      try await PlayHelpers.waitFor(.playing)
      await sleeper.advanceTime(by: .seconds(1))

      try await sleeper.waitForSleepRequests(for: .seconds(10))
      #expect(avPlayer.playCallCount == 2)
      await sleeper.advanceTime(by: .seconds(10))
      try await PlayHelpers.waitFor(.paused)
      try await waitForWidgetStatus(.paused)
      #expect(avPlayer.playCallCount == 2)
    }
  }

  @Test("a newer stop cancels cached widget recovery")
  func newerStopCancelsRecovery() async throws {
    try await LogCapture.withSink { sink in
      try await startWidgetPlayback(cached: true)
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      try await sleeper.waitForSleepRequests(for: .seconds(1))
      await playManager.stop()
      try await PlayHelpers.waitFor(.stopped)
      await sleeper.advanceTime(by: .seconds(20))

      #expect(avPlayer.playCallCount == 1)
      #expect(sharedState.onDeck == nil)
      #expect(
        sink.captured()
          .contains {
            $0.message.contains("event=widgetRouteRecoveryCancelled reason=userStop")
          }
      )
    }
  }

  @Test("remote widget buffering never receives cached recovery", arguments: [false, true])
  func remoteBufferingDoesNotRecover(hasRecentRouteChange: Bool) async throws {
    try await LogCapture.withSink { sink in
      try await startWidgetPlayback(cached: false)
      if hasRecentRouteChange { try await sendRouteChangeAndWaitForConsumption(sink) }
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      avPlayer.pause()
      try await PlayHelpers.waitFor(.paused)
      try await Wait.until(
        { sink.captured().contains { $0.message.contains("event=widgetRouteRecoverySkipped") } },
        { "Expected remote buffering to be excluded from recovery" }
      )
      await sleeper.advanceTime(by: .seconds(20))
      #expect(avPlayer.playCallCount == 1)
      #expect(!sleeper.pendingDurations().contains(.seconds(1)))
      #expect(
        !sink.captured().contains { $0.message.contains("event=widgetRouteRecoveryAttempt") }
      )
    }
  }

  @Test(
    "an unsuccessful recovery stays paused after one timeout, even through an interruption",
    arguments: [false, true]
  )
  func unsuccessfulRecoveryBecomesPaused(hasRecentRouteChange: Bool) async throws {
    try await LogCapture.withSink { sink in
      avPlayer.queuePlayStatuses([.playing, .waitingToPlayAtSpecifiedRate])
      try await startWidgetPlayback(cached: true)
      if hasRecentRouteChange { try await sendRouteChangeAndWaitForConsumption(sink) }
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      avPlayer.pause()
      try await PlayHelpers.waitFor(.paused)
      try await sleeper.waitForSleepRequests(for: .seconds(1))

      await sleeper.advanceTime(by: .seconds(1))
      try await PlayHelpers.waitFor(.waiting)
      try await sleeper.waitForSleepRequests(for: .seconds(10))
      await sleeper.advanceTime(by: .seconds(10))

      try await PlayHelpers.waitFor(.paused)
      try await waitForWidgetStatus(.paused)
      #expect(avPlayer.playCallCount == 2)
      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("event=widgetRouteRecoveryFailed reason=timeout")
            }
        },
        { "Expected the bounded recovery timeout diagnostic" }
      )
      await sleeper.advanceTime(by: .seconds(20))
      #expect(avPlayer.playCallCount == 2)
      #expect(avPlayer.timeControlStatus == .paused)
      #expect(widgetState.playbackStatus == .paused)
      #expect(
        sink.captured().count { $0.message.contains("event=widgetRouteRecoveryAttempt") } == 1
      )

      try await PlayHelpers.beginAudioInterruption()
      PlayHelpers.endAudioInterruption(shouldResume: true)
      // Notifications are handled in order, so a later interruption's pause shows
      // the end was fully handled.
      try await PlayHelpers.beginAudioInterruption()
      #expect(avPlayer.playCallCount == 2)
    }
  }

  @Test("transient playing without progress still times out")
  func transientPlayingWithoutProgressTimesOut() async throws {
    try await LogCapture.withSink { sink in
      avPlayer.queuePlayStatuses([.playing, .playing])
      try await startWidgetPlayback(cached: true)
      try await sendRouteChangeAndWaitForConsumption(sink)
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      avPlayer.pause()
      try await PlayHelpers.waitFor(.paused)
      try await sleeper.waitForSleepRequests(for: .seconds(1))

      await sleeper.advanceTime(by: .seconds(1))
      try await PlayHelpers.waitFor(.playing)
      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)

      try #require(await playManager.widgetRouteRecovery != nil)
      try await sleeper.waitForSleepRequests(for: .seconds(10))
      await sleeper.advanceTime(by: .seconds(10))

      try await PlayHelpers.waitFor(.paused)
      try await waitForWidgetStatus(.paused)
      #expect(avPlayer.playCallCount == 2)
      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("event=widgetRouteRecoveryFailed reason=timeout")
            }
        },
        { "Expected transient playing without progress to reach the recovery timeout" }
      )
    }
  }

  @Test("a backward seek supersedes cached widget recovery", arguments: [false, true])
  func backwardSeekSupersedesRecovery(afterRetry: Bool) async throws {
    try await LogCapture.withSink { sink in
      try await startWidgetPlayback(cached: true)
      await playManager.pause()
      await playManager.seek(to: .seconds(120))
      try await PlayHelpers.waitForPeriodicTimeObserver()
      let result = try await PlayPauseIntent(playing: true).perform()
      withExtendedLifetime(result) {}
      try await PlayHelpers.waitFor(.playing)

      avPlayer.waitingToPlay(waitingReason: .evaluatingBufferingRate)
      try await PlayHelpers.waitFor(.waiting)
      try await sleeper.waitForSleepRequests(for: .seconds(1))
      if afterRetry {
        await sleeper.advanceTime(by: .seconds(1))
        try await sleeper.waitForSleepRequests(for: .seconds(10))
      } else {
        avPlayer.resumePlayback()
      }
      try await PlayHelpers.waitFor(.playing)
      let playCallCount = avPlayer.playCallCount

      await playManager.seekBackward(30)
      try await PlayHelpers.waitForPeriodicTimeObserver()
      avPlayer.advanceTime(to: .seconds(91))
      try await PlayHelpers.waitFor(.seconds(91))
      await sleeper.advanceTime(by: .seconds(1))
      if !afterRetry {
        try await Wait.until(
          { @MainActor in
            avPlayer.playCallCount > playCallCount
              || sink.captured().contains { $0.message.contains("reason=userSeek") }
          },
          { "Expected the scheduled recovery to retry or be cancelled by the seek" }
        )
        if avPlayer.playCallCount > playCallCount {
          try await sleeper.waitForSleepRequests(for: .seconds(10))
        }
      }
      await sleeper.advanceTime(by: .seconds(10))
      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("reason=userSeek")
                || $0.message.contains("event=widgetRouteRecoveryFailed")
            }
        },
        { "Expected recovery cancellation or timeout to finish" }
      )

      #expect(avPlayer.playCallCount == playCallCount)
      #expect(avPlayer.timeControlStatus == .playing)
      try await waitForWidgetStatus(.playing)
    }
  }

  @discardableResult
  private func startWidgetPlayback(cached: Bool) async throws -> PodcastEpisode {
    let unsavedEpisode =
      try cached
      ? Create.unsavedEpisode(cachedFilename: "widget-route-recovery.mp3")
      : Create.unsavedEpisode()
    let podcastEpisode = try await Create.podcastEpisode(unsavedEpisode)
    #expect(try await playManager.load(podcastEpisode))

    let result = try await PlayPauseIntent(playing: true).perform()
    withExtendedLifetime(result) {}
    try await PlayHelpers.waitFor(.playing)
    try await waitForWidgetStatus(.playing)
    return podcastEpisode
  }

  private func sendRouteChangeAndWaitForConsumption(_ sink: LogCapture.Sink) async throws {
    notifier.continuation(for: AVAudioSession.routeChangeNotification)
      .yield(
        Notification(
          name: AVAudioSession.routeChangeNotification,
          userInfo: [
            AVAudioSessionRouteChangeReasonKey:
              AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue
          ]
        )
      )
    try await Wait.until(
      {
        sink.captured()
          .contains {
            $0.label == "Play/manager" && $0.message.contains("Audio route changed")
          }
      },
      { "Expected the route-change notification to be consumed" }
    )
  }

  private func waitForWidgetStatus(_ status: PlaybackStatus) async throws {
    try await Wait.until(
      { @MainActor in widgetState.playbackStatus == status },
      { @MainActor in "Expected widget status \(status), got \(widgetState.playbackStatus)" }
    )
  }
}
