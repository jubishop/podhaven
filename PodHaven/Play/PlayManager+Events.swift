// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import Logging
import MediaPlayer

extension PlayManager {

  private enum MediaServicesResetOutcome: String {
    case awaitingUserAction
    case configurationFailed
    case noEpisode
    case queueStateUnknown
  }

  @MainActor private static func resetAVPlayerScope() {
    Container.shared.avPlayer.reset(.scope)
  }

  // MARK: - Change Handlers

  func setStatus(_ status: PlaybackStatus) {
    Self.log.debug("setStatus: \(status)")
    sharedState.setPlaybackStatus(status)
    queueSpeedDiagnostics.handlePlaybackStatusChange(to: status)
    settleAutoAdvancePlayback(status)

    if status == .stopped {
      do {
        try audioSession.setActive(false, options: .notifyOthersOnDeactivation)
      } catch {
        Self.log.caughtError(
          "setStatus: failed to deactivate audio session",
          error,
          level: .notice
        )
      }
    }
  }

  // Incoming state update from the AVPlayer (in contrast to setRate(_))
  func setPlaybackRate(_ rate: Float) {
    Self.log.debug("setPlaybackRate: \(rate)")
    NowPlayingInfo.setPlaybackRate(rate)
    sharedState.setPlayRate(rate)
  }

  private func isCurrentPlayerEvent(_ source: PodAVPlayerEventSource) async -> Bool {
    guard await podAVPlayer.isCurrent(source) else {
      Self.log.debug("Ignoring stale player event for episode \(source.episodeID)")
      return false
    }
    guard sharedState.onDeck?.id == source.episodeID else {
      Self.log.debug("Ignoring player event without matching on-deck episode \(source.episodeID)")
      return false
    }
    return true
  }

  private func handleItemStatusChange(_ event: PodAVPlayerEvent<PodAVPlayerItemStatus>) async {
    let episodeID = event.source.episodeID
    Self.log.debug("handleItemStatusChange: \(event.value) for episode \(episodeID)")

    switch event.value {
    case .failed(.mediaServicesWereReset):
      Self.log.info(
        "event=mediaServicesResetItemFailure outcome=preservingPlayback episodeID=\(episodeID)"
      )
    case .failed(.other):
      // Another episode's load can still fail before it replaces the failed one.
      var awaitedLoad: Task<Bool, any Error>?
      while case .loading(let load)? = onDeckReplacement(of: episodeID), load != awaitedLoad {
        Self.log.info("event=itemFailureYield outcome=awaitingLoad episodeID=\(episodeID)")
        awaitedLoad = load
        _ = await load.result
        guard await isCurrentPlayerEvent(event.source) else { return }
      }
      let intent: PlaybackFailureIntent = await playbackRequested() ? .play : .pause
      Self.log.warning(
        "handleItemStatusChange: item failed for \(episodeID), recovering with intent: \(intent.rawValue)"
      )
      await handlePlaybackFailure(intent: intent)
    case .readyToPlay, .unknown:
      break
    }
  }

  private func handleDidPlayToEnd(_ episodeID: Episode.ID) async {
    Self.log.debug("handleDidPlayToEnd: \(episodeID)")

    await finishEpisode(episodeID)
  }

  private func logRemoteScrubDecision(
    action: String,
    requestedPosition: TimeInterval,
    sourceEpisodeID: Episode.ID?,
    currentEpisodeID: Episode.ID?,
    eventTimestamp: TimeInterval,
    reason: String? = nil
  ) async {
    let onDeck = sharedState.onDeck
    let avPlayerCurrentTime = await podAVPlayer.currentTime()
    let avPlayerPlaybackStatus = await podAVPlayer.playbackStatus()
    let applicationState = await Container.shared.uiApplication().applicationState
    let routeOutputs = audioSession.currentRouteOutputs.map(\.rawValue)
    let infoCenter = Container.shared.mpNowPlayingInfoCenter()
    let nowPlayingElapsed =
      infoCenter.nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double
    let nowPlayingElapsedString: String
    if let nowPlayingElapsed {
      nowPlayingElapsedString = String(describing: CMTime.seconds(nowPlayingElapsed))
    } else {
      nowPlayingElapsedString = "nil"
    }
    // User-initiated lock-screen scrubs carry an event timestamp stamped at
    // tap time, so the lag against Date() is ~0. System-generated scrubs that
    // arrive mid-AirPods-reconnect appear to be stamped at the internal
    // capture moment (pre-pause), producing a multi-second lag that the user
    // cannot physically replicate. MPRemoteCommandEvent.timestamp base is
    // NSDate.timeIntervalSinceReferenceDate.
    let eventLag = Date().timeIntervalSinceReferenceDate - eventTimestamp
    let secondsSinceEpisodeBecameCurrent: String
    if let onDeckBecameCurrentAt {
      secondsSinceEpisodeBecameCurrent = String(Date().timeIntervalSince(onDeckBecameCurrentAt))
    } else {
      secondsSinceEpisodeBecameCurrent = "nil"
    }

    Self.log.debug(
      """
      \(action) remote scrub
        requestedPosition: \(CMTime.seconds(requestedPosition))
        sourceEpisodeID: \(String(describing: sourceEpisodeID))
        currentEpisodeID: \(String(describing: currentEpisodeID))
        onDeckTitle: \(String(describing: onDeck?.title))
        sharedCurrentTime: \(String(describing: onDeck?.currentTime))
        avPlayerCurrentTime: \(avPlayerCurrentTime)
        nowPlayingElapsed: \(nowPlayingElapsedString)
        sharedPlaybackStatus: \(sharedState.playbackStatus)
        avPlayerPlaybackStatus: \(avPlayerPlaybackStatus?.description ?? "unknown")
        ignoreRemoteScrubCommands: \(ignoreRemoteScrubCommands)
        appState: \(applicationState)
        routeOutputs: \(routeOutputs)
        eventTimestamp: \(eventTimestamp)
        eventLagSeconds: \(eventLag)
        secondsSinceEpisodeBecameCurrent: \(secondsSinceEpisodeBecameCurrent)
        reason: \(reason ?? "accepted")
      """
    )
  }

  private func handleTrackBehaviorChange() async {
    Self.log.debug(
      """
      handleTrackBehaviorChange:
        queueCount: \(sharedState.queueCount)
        onDeck: \(String(describing: sharedState.onDeck?.toString))
        nextTrackBehavior: \(userSettings.nextTrackBehavior)
      """
    )

    await CommandCenter.updateNextTrack()
    NowPlayingInfo.updateQueueCount()
  }

  private func handleSkipIntervalsChange() async {
    Self.log.debug(
      """
      handleSkipIntervalsChange:
        skipForwardInterval: \(userSettings.skipForwardInterval)
        skipBackwardInterval: \(userSettings.skipBackwardInterval)
      """
    )

    await CommandCenter.updateSkipIntervals()
  }

  private func handleScrubbingChange() async {
    Self.log.debug(
      "handleScrubbingChange: commandCenterScrubbingEnabled: \(userSettings.commandCenterScrubbingEnabled)"
    )

    await CommandCenter.updateScrubbing()
  }

  private func cancelLoadForMediaServicesReset() async {
    guard let loadTask else { return }

    loadTask.cancel()
    switch await loadTask.result {
    case .success(let loaded):
      Self.log.debug(
        "cancelLoadForMediaServicesReset: load had already completed, loaded: \(loaded)"
      )
    case .failure(let error):
      Self.log.caughtError(
        "cancelLoadForMediaServicesReset: load task settled",
        error,
        level: .debug
      )
    }
  }

  private func handleMediaServicesReset() async {
    Self.log.info("handleMediaServicesReset: rebuilding audio objects")
    lastMediaServicesResetAt = dateProvider.now

    let previousPlaybackStatus = sharedState.playbackStatus
    let interruptedEpisodeID =
      sharedState.onDeck?.id ?? sharedState.currentEpisodeID ?? onDeckRecoveryEpisodeID
    // An episode the player never loaded resumes at its default rate.
    let interruptedRate: Float?
    if case .awaitingUserAction(let episodeID, _, let rate) = onDeckRecoveryState,
      episodeID == interruptedEpisodeID
    {
      interruptedRate = rate
    } else if sharedState.onDeck != nil {
      interruptedRate = await podAVPlayer.selectedRate
    } else {
      interruptedRate = nil
    }

    await cancelLoadForMediaServicesReset()

    // Clean up the old AVPlayer before resetting, since @DynamicInjected re-resolves
    // on each access — after reset, avPlayer points to the new instance and the old
    // one's observers and player item would be leaked.
    await podAVPlayer.clear()

    let preservedOnDeck: OnDeck?
    if let onDeck = sharedState.onDeck, onDeck.id == interruptedEpisodeID {
      preservedOnDeck = onDeck
    } else {
      preservedOnDeck = nil
    }

    if preservedOnDeck == nil, let interruptedEpisodeID {
      do {
        try await queue.unshift(interruptedEpisodeID)
      } catch {
        Self.log.caughtError(
          """
          handleMediaServicesReset: failed to return interrupted episode to Up Next \
          \(interruptedEpisodeID)
          """,
          error
        )
      }
    }

    await Self.resetAVPlayerScope()
    Self.log.debug("handleMediaServicesReset: reset AVPlayer scope")

    // Re-register on the fresh factory instances
    await CommandCenter.registerRemoteCommandHandlers()
    Self.log.debug("handleMediaServicesReset: remote command handlers re-registered")

    beginMediaServicesRecovery(interruptedEpisodeID: interruptedEpisodeID, rate: interruptedRate)
    Self.log.debug("handleMediaServicesReset: preserved interrupted playback for user action")

    let audioSessionConfigured = await Self.configureAudioSession()
    let resumeEpisode: (id: Episode.ID, title: String)?
    if let preservedOnDeck {
      resumeEpisode = (preservedOnDeck.id, preservedOnDeck.title)
    } else {
      do {
        if let nextEpisode = try await queue.nextEpisode {
          resumeEpisode = (nextEpisode.id, nextEpisode.episode.title)
        } else {
          resumeEpisode = nil
        }
      } catch {
        Self.log.caughtError(
          "handleMediaServicesReset: failed to read the rebuilt Up Next queue",
          error
        )
        resumeEpisode = nil
      }
    }

    let outcome: MediaServicesResetOutcome
    if !audioSessionConfigured {
      outcome = .configurationFailed
    } else if resumeEpisode == nil {
      outcome = .noEpisode
    } else if interruptedEpisodeID == nil, previousPlaybackStatus.stopped {
      outcome = .queueStateUnknown
    } else {
      outcome = .awaitingUserAction
    }

    let interruptedEpisodeIDDescription: String
    if let interruptedEpisodeID {
      interruptedEpisodeIDDescription = String(describing: interruptedEpisodeID)
    } else {
      interruptedEpisodeIDDescription = "nil"
    }
    let resumeEpisodeID: String
    if let resumeEpisode {
      resumeEpisodeID = String(describing: resumeEpisode.id)
    } else {
      resumeEpisodeID = "nil"
    }

    let level: Logger.Level
    switch outcome {
    case .awaitingUserAction, .noEpisode:
      level = .info
    case .configurationFailed, .queueStateUnknown:
      level = .warning
    }
    Self.log.log(
      level: level,
      """
      event=mediaServicesResetHandled outcome=\(outcome.rawValue) \
      previousPlaybackStatus=\(previousPlaybackStatus) \
      interruptedEpisodeID=\(interruptedEpisodeIDDescription) resumeEpisodeID=\(resumeEpisodeID)
      """
    )

    guard case .awaitingUserAction = outcome, let resumeEpisode else { return }

    await alert(
      title: "Audio Services Restarted",
      """
      Your device restarted its audio services. Play “\(resumeEpisode.title)” when you’re ready \
      to resume.
      """
    )
  }

  // MARK: - Notification Tracking

  nonisolated func notificationTracking() {
    let longLivedTasks = Container.shared.longLivedTasks()

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await notification in notifications(AVAudioSession.interruptionNotification) {
        let parsedNotification = AudioInterruption.parse(notification)
        let userInfo = notification.userInfo ?? [:]
        let typeRaw = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt
        let optionsRaw = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt
        let reasonRaw = userInfo[AVAudioSessionInterruptionReasonKey] as? UInt
        let reasonDescription: String
        if let reasonRaw, let reason = AVAudioSession.InterruptionReason(rawValue: reasonRaw) {
          reasonDescription = String(describing: reason)
        } else {
          reasonDescription = "nil"
        }
        Self.log.info(
          """
          Audio interruption notification
            parsed: \(parsedNotification)
            typeRaw: \(String(describing: typeRaw))
            optionsRaw: \(String(describing: optionsRaw))
            reason: \(reasonDescription)
          """
        )

        switch parsedNotification {
        case .began:
          await beginAudioInterruption()
        case .ended(let shouldResume):
          await endAudioInterruption(shouldResume: shouldResume)
        case .ignore:
          break
        }
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await _ in notifications(AVAudioSession.mediaServicesWereLostNotification) {
        Self.log.notice("Media services were lost")
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await _ in notifications(AVAudioSession.mediaServicesWereResetNotification) {
        await handleMediaServicesReset()
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await notification in notifications(AVAudioSession.routeChangeNotification) {
        guard
          let reasonValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
          let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue)
        else { continue }

        let previousRoute =
          notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey]
          as? AVAudioSessionRouteDescription
        let previousOutputs = previousRoute?.outputs.map(\.portType.rawValue) ?? []
        let currentRoute = audioSession.currentRouteOutputs
        let currentOutputs = currentRoute.map(\.rawValue)
        Self.log.info(
          """
          Audio route changed
            reason: \(reason)
            previousOutputs: \(previousOutputs)
            outputs: \(currentOutputs)
          """
        )
        recordAudioRouteChange(
          reason: reason,
          previousOutputs: previousOutputs,
          currentOutputs: currentOutputs
        )

        guard sharedState.onDeck != nil else { continue }
        if reason == .oldDeviceUnavailable { recordRouteLoss(currentOutputs: currentRoute) }
        await podAVPlayer.savePosition()
        await podAVPlayer.audioRouteChanged()
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await notification in notifications(AVPlayerItem.failedToPlayToEndTimeNotification) {
        guard
          let requestID = await podAVPlayer.failurePlaybackRequest(
            for: notification.object as? AVPlayerItem
          ),
          playbackRequestRevision == requestID
        else {
          Self.log.debug(
            "Ignoring failedToPlayToEndTimeNotification without current playback ownership"
          )
          continue
        }

        if let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey]
          as? any Error
        {
          Self.log.caughtError(
            "AVPlayerItem failed to play to end time",
            error,
            level: .warning
          )
        } else {
          Self.log.warning("AVPlayerItem failed to play to end time without an error")
        }

        await handlePlaybackFailure(preserving: requestID)
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await notification in notifications(AVPlayerItem.timeJumpedNotification)
      where await podAVPlayer.isCurrentItem(notification.object as? AVPlayerItem) {
        let time = (notification.object as? AVPlayerItem)?.currentTime()
        Self.log.info("AVPlayerItem time jumped to \(String(describing: time))")
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await notification in notifications(AVPlayerItem.playbackStalledNotification) {
        guard await podAVPlayer.isCurrentItem(notification.object as? AVPlayerItem) else {
          Self.log.warning("Ignoring playbackStalledNotification from non-current item")
          continue
        }
        Self.log.warning("AVPlayerItem playback stalled")
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await notification in notifications(AVPlayerItem.newErrorLogEntryNotification) {
        guard let item = notification.object as? AVPlayerItem else {
          Self.log.warning("Ignoring newErrorLogEntryNotification without a player item")
          continue
        }

        guard await podAVPlayer.isCurrentItem(item) else {
          Self.log.warning("Ignoring newErrorLogEntryNotification from non-current item")
          continue
        }

        guard let errorLog = item.errorLog(), let event = errorLog.events.last else {
          Self.log.warning("Ignoring newErrorLogEntryNotification without an error log entry")
          continue
        }

        Self.log.warning(
          """
          Error log event \(errorLog.events.count) for episode \
          \(String(describing: sharedState.onDeck?.id)): \
          \(event.errorDomain) \(event.errorStatusCode) \
          \(String(describing: event.errorComment))
          """
        )
      }
    }
  }

  // MARK: - Subordinate Async Streams

  nonisolated func asyncStreams() {
    let longLivedTasks = Container.shared.longLivedTasks()

    // CommandCenter

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await command in commandCenterStream.stream {
        switch command {
        case .play:
          await play()
        case .pause:
          await pause()
        case .togglePlayPause:
          await toggle()
        case .skipForward(let interval):
          await seekForward(interval)
        case .skipBackward(let interval):
          await seekBackward(interval)
        case .playbackPosition(let position, let sourceEpisodeID, let eventTimestamp):
          guard let sourceEpisodeID, let onDeck = sharedState.onDeck else {
            await logRemoteScrubDecision(
              action: "dropping",
              requestedPosition: position,
              sourceEpisodeID: sourceEpisodeID,
              currentEpisodeID: sharedState.onDeck?.id,
              eventTimestamp: eventTimestamp,
              reason: "no on-deck episode bound"
            )
            continue
          }
          let currentEpisodeID = onDeck.id

          guard sourceEpisodeID == currentEpisodeID else {
            await logRemoteScrubDecision(
              action: "dropping",
              requestedPosition: position,
              sourceEpisodeID: sourceEpisodeID,
              currentEpisodeID: currentEpisodeID,
              eventTimestamp: eventTimestamp,
              reason: "stale command for non-current episode"
            )
            continue
          }

          if ignoreRemoteScrubCommands {
            await logRemoteScrubDecision(
              action: "ignoring",
              requestedPosition: position,
              sourceEpisodeID: sourceEpisodeID,
              currentEpisodeID: currentEpisodeID,
              eventTimestamp: eventTimestamp,
              reason: "transition in progress"
            )
            continue
          }

          // iOS can redeliver the tail of the finished episode's lock-screen
          // drag as a fresh scrub stamped with the new episode's ID and mapped
          // onto its full duration. Just after a transition the new episode is
          // still at its start, so honoring a scrub that lands at the very end
          // would instantly finish the episode the user only moved to. The
          // time-based suppression above is the first defence; this guard
          // outlasts it but only ever blocks scrubs to the end of a
          // still-at-the-start episode, and unlike the suppression window it
          // also covers manual next/previous transitions.
          let onDeckDuration = onDeck.duration.seconds
          let playbackTime = await currentPlaybackTime().seconds
          if onDeckDuration > remoteScrubEndEpsilon,
            position >= onDeckDuration - remoteScrubEndEpsilon,
            playbackTime < remoteScrubJustStartedThreshold
          {
            await logRemoteScrubDecision(
              action: "dropping",
              requestedPosition: position,
              sourceEpisodeID: sourceEpisodeID,
              currentEpisodeID: currentEpisodeID,
              eventTimestamp: eventTimestamp,
              reason: "scrub to end of just-started episode"
            )
            continue
          }

          await logRemoteScrubDecision(
            action: "applying",
            requestedPosition: position,
            sourceEpisodeID: sourceEpisodeID,
            currentEpisodeID: currentEpisodeID,
            eventTimestamp: eventTimestamp
          )
          await seek(to: CMTime.seconds(position))
        case .changePlaybackRate(let rate):
          await setRate(rate)
        case .nextEpisode:
          switch userSettings.nextTrackBehavior {
          case .nextEpisode:
            await finishEpisode()
          case .skipInterval:
            await seekForward()
          case .nextChapter:
            await seekToNextChapter()
          }
        case .previousEpisode:
          switch userSettings.nextTrackBehavior {
          case .nextEpisode:
            await seek(to: .zero)
          case .skipInterval:
            await seekBackward()
          case .nextChapter:
            await seekToPreviousChapter()
          }
        case .bookmark(let sourceEpisodeID):
          guard let sourceEpisodeID else {
            Self.log.debug("bookmark command received with no on-deck episode, ignoring")
            continue
          }
          await toggleSaveInCache(sourceEpisodeID)
        case .like(let sourceEpisodeID):
          guard let sourceEpisodeID else {
            Self.log.debug("like command received with no on-deck episode, ignoring")
            continue
          }
          switch userSettings.commandCenterLikeAction {
          case .love: await toggleRating(.loved, for: sourceEpisodeID)
          case .like: await toggleRating(.liked, for: sourceEpisodeID)
          case .saveInCache: await toggleSaveInCache(sourceEpisodeID)
          case .addTag(let tagID): await toggleTag(tagID, for: sourceEpisodeID)
          }
        case .dislike(let sourceEpisodeID):
          guard let sourceEpisodeID else {
            Self.log.debug("dislike command received with no on-deck episode, ignoring")
            continue
          }
          switch userSettings.commandCenterDislikeAction {
          case .dislike: await toggleRating(.disliked, for: sourceEpisodeID)
          case .addTag(let tagID): await toggleTag(tagID, for: sourceEpisodeID)
          }
        }
      }
    }

    // PodAVPlayer

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await event in await podAVPlayer.itemStatusStream
      where await isCurrentPlayerEvent(event.source) {
        await handleItemStatusChange(event)
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await event in await podAVPlayer.currentTimeStream
      where await isCurrentPlayerEvent(event.source) {
        setCurrentTime(event.value)
        handleWidgetRouteRecoveryProgress(event)
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await event in await podAVPlayer.rateStream where await isCurrentPlayerEvent(event.source)
      {
        setPlaybackRate(event.value)
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await event in await podAVPlayer.controlStatusStream
      where await isCurrentPlayerEvent(event.source) {
        let controlStatus = event.value.status
        Self.log.debug("AVPlayer timeControlStatus changed to: \(controlStatus)")
        switch controlStatus {
        case .paused:
          setStatus(.paused)
        case .playing:
          setStatus(.playing)
        case .waiting:
          setStatus(.waiting)
        case .loading(_), .stopped:
          Assert.fatal("\(controlStatus) from PodAVPlayer?")
        }
        await handleWidgetRouteRecoveryStatus(event)
        await pairRouteLoss(with: controlStatus)
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await source in await podAVPlayer.didPlayToEndStream
      where await isCurrentPlayerEvent(source) {
        await handleDidPlayToEnd(source.episodeID)
      }
    }

    // UserSettings

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await _ in userSettings.$nextTrackBehavior.stream() {
        Self.log.debug("nextTrackBehavior changed to: \(userSettings.nextTrackBehavior)")
        await handleTrackBehaviorChange()
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await _ in userSettings.$skipForwardInterval.stream() {
        Self.log.debug("skipForwardInterval changed to: \(userSettings.skipForwardInterval)s")
        await handleSkipIntervalsChange()
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await _ in userSettings.$skipBackwardInterval.stream() {
        Self.log.debug("skipBackwardInterval changed to: \(userSettings.skipBackwardInterval)s")
        await handleSkipIntervalsChange()
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await _ in userSettings.$commandCenterScrubbingEnabled.stream() {
        Self.log.debug(
          "commandCenterScrubbingEnabled changed to: \(userSettings.commandCenterScrubbingEnabled)"
        )
        await handleScrubbingChange()
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await _ in userSettings.$alwaysShowPodcastImageForOnDeck.stream() {
        refetchOnDeckImage()
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await _ in userSettings.$commandCenterLikeAction.stream() {
        await CommandCenter.updateFeedbackCommands()
      }
    }

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await _ in userSettings.$commandCenterDislikeAction.stream() {
        await CommandCenter.updateFeedbackCommands()
      }
    }

    // SharedState

    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await _ in sharedState.$queuedPodcastEpisodes.stream() {
        Self.log.debug("queue changed, count: \(sharedState.queueCount)")
        await handleTrackBehaviorChange()
      }
    }

    // onDeck re-emits whenever the current episode's row changes (rating,
    // saveInCache, tags from any source), keeping the bookmark and like/dislike
    // active states in sync.
    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await _ in sharedState.$onDeck.stream() {
        await CommandCenter.updateBookmark()
        await CommandCenter.updateFeedbackCommands()
      }
    }

    // Tag renames/adds/deletes change the "Add Tag" feedback button titles and
    // can orphan a configured tag, so keep the like/dislike titles in sync.
    longLivedTasks.run { @PlayActor [weak self] in
      guard let self else { return }
      for await _ in sharedState.$tags.stream() {
        await CommandCenter.updateFeedbackCommands()
      }
    }
  }
}
