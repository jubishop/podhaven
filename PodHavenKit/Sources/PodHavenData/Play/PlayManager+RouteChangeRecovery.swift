// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
package import Foundation
import Logging
import PodHavenKit

extension PlayManager {
  public enum PlaybackRequestOrigin: String, Sendable {
    case application
    case widget
  }

  package struct AudioRouteChange {
    let currentOutputs: [String]
    package let id: UUID
    let occurredAt: Date
    let previousOutputs: [String]
    let reason: AudioSession.RouteChangeReason
  }

  // Apple promises neither that AVPlayer pauses for a lost route nor which of the
  // pause and the route change comes first, so a lost route counts as a pause
  // only once paired with an unrequested pause under the same playback request.
  // A pause after the loss pairs only within the route change association
  // window, so a loss AVPlayer played through can't claim a later pause.
  enum RouteLossPause {
    case none
    case awaitingPause(revision: UUID, routeLostAt: Date)
    case awaitingRouteLoss(revision: UUID)
  }

  package struct WidgetRouteRecovery {
    enum Phase {
      case requested
      case retrying(waitingAt: CMTime, routeChangeID: UUID?)
      case retryScheduled(waitingAt: CMTime, routeChangeID: UUID?)
      case routeChanged(UUID)
      case timingOut(waitingAt: CMTime, routeChangeID: UUID?)
      case waiting(at: CMTime, routeChangeID: UUID?)
    }

    let episodeID: Episode.ID
    let isFromCache: Bool
    var phase: Phase
    let playerSource: PodAVPlayerEventSource
    package let requestID: UUID
    let requestedAt: Date
    let requestedTime: CMTime
  }

  func beginPlaybackRequest(
    origin: PlaybackRequestOrigin,
    requestID: UUID,
    episodeID: Episode.ID,
    snapshot: PodAVPlayerPlaybackSnapshot
  ) async {
    let applicationState = await Container.shared.applicationStateName()()
    guard playbackRequestRevision == requestID, sharedState.onDeck?.id == episodeID else { return }
    let routeOutputs = audioSession.currentRouteOutputs.map(\.rawValue)
    let routeAge: String
    if let latestAudioRouteChange {
      routeAge = String(dateProvider.now.timeIntervalSince(latestAudioRouteChange.occurredAt))
    } else {
      routeAge = "none"
    }
    Self.log.info(
      """
      event=playRequest requestID=\(requestID) origin=\(origin.rawValue) episodeID=\(episodeID) \
      playerGeneration=\(String(describing: snapshot.source?.generation)) \
      appState=\(applicationState) currentTime=\(snapshot.currentTime) \
      itemStatus=\(String(describing: snapshot.itemStatus)) cached=\(snapshot.isFromCache) \
      timeControlStatus=\(snapshot.status?.description ?? "unknown") \
      waitingReason=\(String(describing: snapshot.waitingReason)) routeOutputs=\(routeOutputs) \
      routeAgeSeconds=\(routeAge)
      """
    )

    guard origin == .widget, let playerSource = snapshot.source else { return }
    let routeChangeID: UUID?
    if let latestAudioRouteChange {
      let elapsed = dateProvider.now.timeIntervalSince(latestAudioRouteChange.occurredAt)
      routeChangeID =
        elapsed >= 0 && elapsed <= routeChangeAssociationWindow ? latestAudioRouteChange.id : nil
    } else {
      routeChangeID = nil
    }
    let phase: WidgetRouteRecovery.Phase =
      if let routeChangeID {
        .routeChanged(routeChangeID)
      } else {
        .requested
      }
    widgetRouteRecovery = WidgetRouteRecovery(
      episodeID: episodeID,
      isFromCache: snapshot.isFromCache,
      phase: phase,
      playerSource: playerSource,
      requestID: requestID,
      requestedAt: dateProvider.now,
      requestedTime: snapshot.currentTime
    )
  }

  package func recordAudioRouteChange(
    reason: AudioSession.RouteChangeReason,
    previousOutputs: [String],
    currentOutputs: [String]
  ) {
    let routeChange = AudioRouteChange(
      currentOutputs: currentOutputs,
      id: UUID(),
      occurredAt: dateProvider.now,
      previousOutputs: previousOutputs,
      reason: reason
    )
    latestAudioRouteChange = routeChange
    guard var recovery = widgetRouteRecovery else { return }

    let elapsed = dateProvider.now.timeIntervalSince(recovery.requestedAt)
    switch recovery.phase {
    case .requested where elapsed >= 0 && elapsed <= routeChangeAssociationWindow:
      recovery.phase = .routeChanged(routeChange.id)
    case .routeChanged:
      recovery.phase = .routeChanged(routeChange.id)
    case .waiting(let waitingAt, _):
      guard elapsed >= 0 && elapsed <= routeChangeAssociationWindow else { return }
      recovery.phase = .waiting(at: waitingAt, routeChangeID: routeChange.id)
    case .retryScheduled(let waitingAt, _):
      guard elapsed >= 0 && elapsed <= routeChangeAssociationWindow else { return }
      recovery.phase = .retryScheduled(waitingAt: waitingAt, routeChangeID: routeChange.id)
    case .requested, .retrying, .timingOut:
      return
    }
    widgetRouteRecovery = recovery
    Self.log.debug(
      """
      event=widgetRouteRecoveryRouteAssociated requestID=\(recovery.requestID) \
      episodeID=\(recovery.episodeID) playerGeneration=\(recovery.playerSource.generation) \
      routeChangeID=\(routeChange.id) reason=\(reason) previousOutputs=\(previousOutputs) \
      currentOutputs=\(currentOutputs)
      """
    )
    scheduleWidgetRouteRecoveryFromWaiting(recovery)
  }

  func recordRouteLoss(currentOutputs: [AudioSession.Port]) {
    // No pause can confirm a route lost while an interruption holds playback
    // paused, so a loss that leaves only the device's own outputs forfeits the
    // resume; a call's Bluetooth profile switch keeps a private output.
    if interruptedPlayback == .resumable,
      currentOutputs.allSatisfy({ $0 == .builtInSpeaker || $0 == .builtInReceiver })
    {
      interruptedPlayback = .none
      Self.log.info("event=interruptedResumeForfeited reason=routeLoss")
    }
    let revision = playbackRequestRevision
    guard case .awaitingRouteLoss(revision) = routeLossPause else {
      routeLossPause = .awaitingPause(revision: revision, routeLostAt: dateProvider.now)
      return
    }
    routeLossPause = .none
    recordSystemPause(reason: "routeLoss")
  }

  // Any other status, a requested pause, or one a widget route recovery may
  // still answer with a retry ends the pairing.
  func pairRouteLoss(with status: PlaybackStatus) async {
    guard status == .paused else {
      routeLossPause = .none
      return
    }
    let revision = playbackRequestRevision
    let playRequested = await podAVPlayer.playRequested(by: revision)
    guard playRequested, playbackRequestRevision == revision, widgetRouteRecovery == nil else {
      routeLossPause = .none
      return
    }
    guard case .awaitingPause(revision, let routeLostAt) = routeLossPause,
      (0...routeChangeAssociationWindow).contains(dateProvider.now.timeIntervalSince(routeLostAt))
    else {
      routeLossPause = .awaitingRouteLoss(revision: revision)
      return
    }
    routeLossPause = .none
    recordSystemPause(reason: "routeLoss")
  }

  package func handleWidgetRouteRecoveryStatus(_ event: PodAVPlayerEvent<PodAVPlayerControlStatus>)
    async
  {
    guard let requestID = widgetRouteRecovery?.requestID else { return }
    let snapshot = await podAVPlayer.playbackSnapshot()
    guard var recovery = ownedWidgetRouteRecovery(requestID: requestID),
      recovery.playerSource == event.source
    else { return }
    guard snapshot.source == recovery.playerSource,
      sharedState.onDeck?.id == recovery.episodeID
    else {
      cancelWidgetRouteRecovery(reason: "playbackOwnershipChanged")
      return
    }

    switch event.value.status {
    case .waiting:
      switch recovery.phase {
      case .requested, .routeChanged, .waiting:
        guard event.value.waitingReason == .evaluatingBufferingRate else { return }
        let routeChangeID: UUID?
        if case .routeChanged(let id) = recovery.phase {
          routeChangeID = id
        } else if case .waiting(_, let id) = recovery.phase {
          routeChangeID = id
        } else {
          routeChangeID = nil
        }
        recovery.phase = .waiting(at: snapshot.currentTime, routeChangeID: routeChangeID)
        widgetRouteRecovery = recovery
        scheduleWidgetRouteRecoveryFromWaiting(recovery)
      case .retryScheduled, .retrying, .timingOut:
        break
      }
    case .paused:
      switch recovery.phase {
      case .waiting(let waitingAt, let routeChangeID):
        guard recovery.isFromCache else {
          skipWidgetRouteRecovery(recovery, reason: "notCached")
          return
        }
        guard !routeRecoveryHasProgressed(snapshot.currentTime, since: recovery.requestedTime)
        else {
          skipWidgetRouteRecovery(recovery, reason: "timeAdvanced")
          return
        }
        recovery.phase = .retryScheduled(
          waitingAt: waitingAt,
          routeChangeID: routeChangeID
        )
        widgetRouteRecovery = recovery
        scheduleWidgetRouteRecovery(recovery)
      case .requested, .routeChanged:
        skipWidgetRouteRecovery(recovery, reason: "noBufferEvaluation")
      case .retrying:
        failWidgetRouteRecovery(recovery, reason: "pausedAfterRetry")
      case .retryScheduled, .timingOut:
        break
      }
    case .playing:
      switch recovery.phase {
      case .waiting, .retryScheduled:
        break
      case .retrying:
        scheduleWidgetRouteRecoveryTimeout(requestID: recovery.requestID)
      case .requested, .routeChanged, .timingOut:
        break
      }
    case .loading, .stopped:
      cancelWidgetRouteRecovery(reason: "playbackStateChanged")
    }
  }

  func handleWidgetRouteRecoveryProgress(_ event: PodAVPlayerEvent<CMTime>) {
    guard let recovery = widgetRouteRecovery else { return }
    guard recovery.playerSource == event.source else {
      cancelWidgetRouteRecovery(reason: "playerGenerationChanged")
      return
    }
    guard routeRecoveryHasProgressed(event.value, since: recovery.requestedTime) else { return }
    switch recovery.phase {
    case .retrying, .timingOut:
      succeedWidgetRouteRecovery(recovery, currentTime: event.value)
    case .requested, .retryScheduled, .routeChanged, .waiting:
      cancelWidgetRouteRecovery(reason: "timeAdvanced")
    }
  }

  func cancelWidgetRouteRecovery(reason: String) {
    guard let recovery = widgetRouteRecovery else { return }
    widgetRouteRecoveryTask?.cancel()
    widgetRouteRecoveryTask = nil
    widgetRouteRecovery = nil
    Self.log.debug(
      """
      event=widgetRouteRecoveryCancelled reason=\(reason) requestID=\(recovery.requestID) \
      episodeID=\(recovery.episodeID) playerGeneration=\(recovery.playerSource.generation) \
      phase=\(routeRecoveryPhaseDescription(recovery.phase))
      """
    )
  }

  private func scheduleWidgetRouteRecoveryFromWaiting(_ recovery: WidgetRouteRecovery) {
    guard recovery.isFromCache,
      case .waiting(let waitingAt, let routeChangeID) = recovery.phase
    else { return }
    var recovery = recovery
    recovery.phase = .retryScheduled(waitingAt: waitingAt, routeChangeID: routeChangeID)
    widgetRouteRecovery = recovery
    scheduleWidgetRouteRecovery(recovery)
  }

  private func scheduleWidgetRouteRecovery(_ recovery: WidgetRouteRecovery) {
    guard case .retryScheduled = recovery.phase else { return }
    widgetRouteRecoveryTask?.cancel()
    Self.log.info(
      """
      event=widgetRouteRecoveryScheduled requestID=\(recovery.requestID) \
      episodeID=\(recovery.episodeID) playerGeneration=\(recovery.playerSource.generation) \
      phase=\(routeRecoveryPhaseDescription(recovery.phase))
      """
    )
    widgetRouteRecoveryTask = Task { @PlayActor [weak self] in
      guard let self else { return }
      do {
        try await sleeper.sleep(for: routeChangeRecoveryDelay)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      await performWidgetRouteRecovery(requestID: recovery.requestID)
    }
  }

  private func performWidgetRouteRecovery(requestID: UUID) async {
    let player = await podAVPlayer
    let snapshot = await player.playbackSnapshot()
    guard var recovery = ownedWidgetRouteRecovery(requestID: requestID),
      case .retryScheduled(let waitingAt, let routeChangeID) = recovery.phase
    else { return }
    guard sharedState.onDeck?.id == recovery.episodeID,
      snapshot.source == recovery.playerSource,
      snapshot.isFromCache,
      snapshot.status == .paused || snapshot.status == .waiting || snapshot.status == .playing,
      !routeRecoveryHasProgressed(snapshot.currentTime, since: recovery.requestedTime)
    else {
      cancelWidgetRouteRecovery(reason: "retryOwnershipChanged")
      return
    }

    recovery.phase = .retrying(waitingAt: waitingAt, routeChangeID: routeChangeID)
    widgetRouteRecovery = recovery
    Self.log.notice(
      """
      event=widgetRouteRecoveryAttempt requestID=\(requestID) episodeID=\(recovery.episodeID) \
      playerGeneration=\(recovery.playerSource.generation) \
      routeChangeID=\(String(describing: routeChangeID)) \
      currentTime=\(snapshot.currentTime) itemStatus=\(String(describing: snapshot.itemStatus)) \
      cached=\(snapshot.isFromCache) timeControlStatus=\(snapshot.status?.description ?? "unknown") \
      waitingReason=\(String(describing: snapshot.waitingReason))
      """
    )

    let result = await player.play(requestID: requestID, ifCurrent: recovery.playerSource)
    guard let currentRecovery = ownedWidgetRouteRecovery(requestID: requestID) else { return }
    guard let result else {
      cancelWidgetRouteRecovery(reason: "retryOwnershipChanged")
      return
    }
    switch result.status {
    case .playing:
      setStatus(.playing)
      scheduleWidgetRouteRecoveryTimeout(requestID: currentRecovery.requestID)
    case .waiting:
      setStatus(.waiting)
      scheduleWidgetRouteRecoveryTimeout(requestID: currentRecovery.requestID)
    case .paused:
      setStatus(.paused)
      failWidgetRouteRecovery(currentRecovery, reason: "pausedAfterRetry")
    case .loading, .stopped, .none:
      failWidgetRouteRecovery(currentRecovery, reason: "playbackStateChanged")
    }
  }

  private func scheduleWidgetRouteRecoveryTimeout(requestID: UUID) {
    guard var recovery = widgetRouteRecovery, recovery.requestID == requestID,
      case .retrying(let waitingAt, let routeChangeID) = recovery.phase
    else { return }
    recovery.phase = .timingOut(waitingAt: waitingAt, routeChangeID: routeChangeID)
    widgetRouteRecovery = recovery
    widgetRouteRecoveryTask?.cancel()
    widgetRouteRecoveryTask = Task { @PlayActor [weak self] in
      guard let self else { return }
      do {
        try await sleeper.sleep(for: routeChangeRecoveryTimeout)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      await timeOutWidgetRouteRecovery(requestID: recovery.requestID)
    }
  }

  private func timeOutWidgetRouteRecovery(requestID: UUID) async {
    let player = await podAVPlayer
    let snapshot = await player.playbackSnapshot()
    guard let recovery = ownedWidgetRouteRecovery(requestID: requestID),
      case .timingOut = recovery.phase
    else { return }
    guard sharedState.onDeck?.id == recovery.episodeID,
      snapshot.source == recovery.playerSource
    else {
      cancelWidgetRouteRecovery(reason: "timeoutOwnershipChanged")
      return
    }
    if routeRecoveryHasProgressed(snapshot.currentTime, since: recovery.requestedTime) {
      succeedWidgetRouteRecovery(recovery, currentTime: snapshot.currentTime)
      return
    }

    Self.log.info(
      """
      event=widgetRouteRecoveryTimeout requestID=\(requestID) episodeID=\(recovery.episodeID) \
      playerGeneration=\(recovery.playerSource.generation) currentTime=\(snapshot.currentTime) \
      timeControlStatus=\(snapshot.status?.description ?? "unknown")
      """
    )
    let paused = await player.pause(requestID: requestID, ifCurrent: recovery.playerSource)
    guard let currentRecovery = ownedWidgetRouteRecovery(requestID: requestID) else { return }
    guard paused else {
      cancelWidgetRouteRecovery(reason: "timeoutOwnershipChanged")
      return
    }
    failWidgetRouteRecovery(currentRecovery, reason: "timeout")
    recordSystemPause(reason: "widgetRouteRecoveryTimeout")
  }

  private func ownedWidgetRouteRecovery(requestID: UUID) -> WidgetRouteRecovery? {
    guard playbackRequestRevision == requestID,
      let recovery = widgetRouteRecovery, recovery.requestID == requestID
    else { return nil }
    return recovery
  }

  private func skipWidgetRouteRecovery(_ recovery: WidgetRouteRecovery, reason: String) {
    widgetRouteRecoveryTask?.cancel()
    widgetRouteRecoveryTask = nil
    widgetRouteRecovery = nil
    Self.log.debug(
      """
      event=widgetRouteRecoverySkipped reason=\(reason) requestID=\(recovery.requestID) \
      episodeID=\(recovery.episodeID) playerGeneration=\(recovery.playerSource.generation) \
      phase=\(routeRecoveryPhaseDescription(recovery.phase)) cached=\(recovery.isFromCache)
      """
    )
  }

  private func succeedWidgetRouteRecovery(_ recovery: WidgetRouteRecovery, currentTime: CMTime) {
    widgetRouteRecoveryTask?.cancel()
    widgetRouteRecoveryTask = nil
    widgetRouteRecovery = nil
    Self.log.notice(
      """
      event=widgetRouteRecoverySucceeded reason=timeAdvanced requestID=\(recovery.requestID) \
      episodeID=\(recovery.episodeID) playerGeneration=\(recovery.playerSource.generation) \
      requestedTime=\(recovery.requestedTime) currentTime=\(currentTime)
      """
    )
  }

  private func failWidgetRouteRecovery(_ recovery: WidgetRouteRecovery, reason: String) {
    widgetRouteRecoveryTask?.cancel()
    widgetRouteRecoveryTask = nil
    widgetRouteRecovery = nil
    setStatus(.paused)
    Self.log.warning(
      """
      event=widgetRouteRecoveryFailed reason=\(reason) requestID=\(recovery.requestID) \
      episodeID=\(recovery.episodeID) playerGeneration=\(recovery.playerSource.generation)
      """
    )
  }

  private func routeRecoveryHasProgressed(_ time: CMTime, since startTime: CMTime) -> Bool {
    time.seconds - startTime.seconds > routeChangeProgressTolerance
  }

  private func routeRecoveryPhaseDescription(_ phase: WidgetRouteRecovery.Phase) -> String {
    switch phase {
    case .requested:
      "requested"
    case .retrying:
      "retrying"
    case .retryScheduled:
      "retryScheduled"
    case .routeChanged:
      "routeChanged"
    case .timingOut:
      "timingOut"
    case .waiting:
      "waiting"
    }
  }
}
