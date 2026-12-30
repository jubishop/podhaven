// Copyright Justin Bishop, 2025

import AVFoundation
import Combine
import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import Logging
import Nuke
import SwiftUI
import Tagged

extension Container {
  var playManager: Factory<PlayManager> {
    Factory(self) { PlayManager() }.scope(.cached)
  }
}

@PlayActor
final class PlayManager {
  private enum LoadTransitionOutcome {
    case didNotLoad
    case failed(Episode.ID)
    case succeeded
  }

  private enum LoadTransitionState: Equatable {
    case preservingPlayback
    case ownsAudioSession
    case ownsPlaybackState
    case establishedPlayback(Episode.ID)
  }

  private enum LoadTransitionPlayback: Equatable {
    case automatic
    case paused
    case requested(origin: PlaybackRequestOrigin, requestID: UUID)
  }

  enum InterruptedPlayback {
    case none
    case resumable
  }

  private final class LoadTransition {
    var id: UUID
    var loadingEpisodeID: Episode.ID?
    var playback = LoadTransitionPlayback.automatic
    var playbackRequests: (accepted: UUID, superseded: Set<UUID>)?
    var state = LoadTransitionState.preservingPlayback
    var finishedIDs: Set<Episode.ID> = []
    init(id: UUID) { self.id = id }
  }

  enum SelectionResult {
    case ready, superseded, unavailable
  }

  nonisolated private let playbackRevision = Broadcast(UUID())
  nonisolated var playbackRequestRevision: UUID { playbackRevision.value }
  nonisolated var playbackRequests: AsyncStream<UUID> { playbackRevision.stream() }

  @DynamicInjected(\.audioSession) var audioSession
  @DynamicInjected(\.cacheManager) var cacheManager
  @DynamicInjected(\.commandCenterStream) var commandCenterStream
  @DynamicInjected(\.continuousClockNow) var continuousClockNow
  @DynamicInjected(\.dateProvider) var dateProvider
  @DynamicInjected(\.fileManager) var fileManager
  @DynamicInjected(\.imagePipeline) var imagePipeline
  @DynamicInjected(\.notifications) var notifications
  @DynamicInjected(\.queue) var queue
  @DynamicInjected(\.queueSpeedDiagnostics) var queueSpeedDiagnostics
  @DynamicInjected(\.repo) var repo
  @DynamicInjected(\.sharedState) var sharedState
  @DynamicInjected(\.sleeper) var sleeper
  @DynamicInjected(\.stateManager) var stateManager
  @DynamicInjected(\.userSettings) var userSettings

  var alert: Alert { get async { await Container.shared.alert() } }
  var podAVPlayer: PodAVPlayer { get async { await Container.shared.podAVPlayer() } }
  var settledOnDeckID: Episode.ID? {
    guard loadTransition == nil, !pendingPlaybackRequest.isPlay else { return nil }
    return sharedState.onDeck?.id
  }

  // What a play would start. While another episode replaces the current one, that is the new one,
  // or nothing until it is known.
  var episodeIDToPlay: Episode.ID? {
    if let lookup = onDeckRecoveryLookup, lookup.requestID == playbackRequestRevision {
      return lookup.episodeID
    }
    if let loadTransition { return loadTransition.loadingEpisodeID }
    return sharedState.onDeck?.id ?? sharedState.currentEpisodeID
  }

  func onDeckReplacement(of episodeID: Episode.ID) -> OnDeckReplacement? {
    guard let loadTransition,
      loadTransition.loadingEpisodeID != episodeID || loadTransition.finishedIDs.contains(episodeID)
    else { return nil }
    guard loadTransition.loadingEpisodeID != nil, let loadTask else { return .clearing }
    return .loading(loadTask)
  }

  nonisolated static let log = Log.as(LogSubsystem.Play.manager)

  // MARK: - Configurable Constants

  let recoveryDebounceInterval: Duration = .seconds(5)
  let routeChangeAssociationWindow: TimeInterval = 5
  let routeChangeProgressTolerance: TimeInterval = 0.5
  let routeChangeRecoveryDelay: Duration = .seconds(1)
  let routeChangeRecoveryTimeout: Duration = .seconds(10)
  private let remoteScrubSuppressionDuration: Duration = .seconds(1)
  // A remote scrub landing within this distance of the episode duration counts
  // as a scrub to the very end.
  let remoteScrubEndEpsilon: TimeInterval = 2
  // Below this playback position an episode counts as just-started, so a
  // scrub-to-end is almost certainly a stale gesture rather than intent.
  let remoteScrubJustStartedThreshold: TimeInterval = 3

  // MARK: - State Management

  var autoAdvance: AutoAdvance?
  var lastRecoveryAttempt: (episodeID: Episode.ID, time: ContinuousClock.Instant)?
  var lastMediaServicesResetAt: Date?
  var latestAudioRouteChange: AudioRouteChange?
  var imageFetchTask: Task<Void, Never>?
  private var loadTransition: LoadTransition?
  private(set) var loadTask: Task<Bool, any Error>?
  private let startOnce = AsyncOnce()
  private let startStreamConsumersOnce = Once()
  private(set) var ignoreRemoteScrubCommands = false
  var interruptedPlayback = InterruptedPlayback.none
  private var restartScrubCommandsTask: Task<Void, any Error>?
  var onDeckBecameCurrentAt: Date?
  private var lastLoggedTime = Date.distantPast
  private var lastNowPlayingElapsedWrite: CMTime?
  var onDeckRecoveryState = OnDeckRecoveryState.none
  var onDeckRecoveryLookup: (episodeID: Episode.ID, requestID: UUID)?
  var onDeckRecoveryPositionSave: Task<Void, Never>?
  var pendingPlaybackRequest = PendingPlaybackRequest.none
  var playbackFailureRecovery: (episodeID: Episode.ID, requestID: UUID)?
  var routeLossPause = RouteLossPause.none
  var widgetRouteRecovery: WidgetRouteRecovery?
  var widgetRouteRecoveryTask: Task<Void, Never>?

  // MARK: - Initialization

  fileprivate nonisolated init() {}

  nonisolated func startStreamConsumers() {
    startStreamConsumersOnce.run {
      Self.log.debug("startStreamConsumers: executing")

      notificationTracking()
      asyncStreams()
    }
  }

  // Audio session and command handlers must already be configured.
  func start() async {
    await startOnce.run {
      Self.log.debug("start: executing")

      self.startStreamConsumers()
      await self.restorePersistedEpisodeIfNeeded(preserving: self.playbackRequestRevision)
    }
  }

  // A caller that made this load's playback request passes the one it superseded.
  @discardableResult
  func load(
    _ podcastEpisode: PodcastEpisode,
    preserving requestID: UUID? = nil,
    superseding supersededRequest: UUID? = nil
  ) async throws -> Bool {
    let supersededRequest = requestID == nil ? playbackRequestRevision : supersededRequest
    if let requestID {
      guard playbackRequestRevision == requestID else { throw CancellationError() }
    } else {
      newPlaybackRequest(UUID())
    }
    let acceptedRevision = playbackRequestRevision
    var supersededRequests: Set<UUID> = []
    if let supersededRequest { supersededRequests.insert(supersededRequest) }
    // Superseding an in-flight load's request takes over the requests it would hand back.
    if let inFlight = loadTransition?.playbackRequests, inFlight.accepted == supersededRequest {
      supersededRequests.formUnion(inFlight.superseded)
    }
    cancelWidgetRouteRecovery(reason: "newLoad")
    let restoresPersistedEpisode =
      sharedState.onDeck == nil && sharedState.currentEpisodeID == podcastEpisode.id
    let recoveryEpisode = try await onDeckRecoveryEpisode(whenLoading: podcastEpisode)
    guard playbackRequestRevision == acceptedRevision else { throw CancellationError() }
    let loadID = claimLoadTransition(for: podcastEpisode.id)
    loadTransition?.playbackRequests = (acceptedRevision, supersededRequests)

    let task = Task<Bool, any Error> { [weak self, supersededRequests] in
      guard let self else { return false }
      do {
        let loaded = try await performLoad(
          podcastEpisode,
          loadID: loadID,
          requestID: acceptedRevision
        )
        let outcome: LoadTransitionOutcome = loaded ? .succeeded : .didNotLoad
        await finishLoadTransition(loadID, outcome: outcome)
        if !loaded {
          await deferPlayback(of: podcastEpisode.id, from: supersededRequests, to: acceptedRevision)
        }
        return loaded
      } catch {
        await Task { [weak self] in
          guard let self else { return }
          await finishLoadTransition(loadID, outcome: .failed(podcastEpisode.id))
        }
        .value
        throw error
      }
    }

    loadTask = task
    do {
      return try await task.value
    } catch {
      // A pause supersedes the request without replacing the load.
      let isCurrent = { [self] in playbackRequestRevision == acceptedRevision || !task.isCancelled }
      guard isCurrent() else { throw error }
      if let recoveryEpisode {
        await restoreOnDeckRecovery(afterFailedLoad: recoveryEpisode, unlessSuperseded: isCurrent)
      } else if restoresPersistedEpisode, !task.isCancelled, sharedState.onDeck == nil,
        case .none = onDeckRecoveryState
      {
        await beginFailedRestoreRecovery(podcastEpisode)
      }
      throw error
    }
  }

  private func newPlaybackRequest(_ requestID: UUID) {
    playbackRevision.new(requestID)
    supersedeAutoAdvance(by: requestID)
    pendingPlaybackRequest = .none
  }

  private func claimLoadTransition(for episodeID: Episode.ID?) -> UUID {
    let loadID = UUID()
    loadTransition = loadTransition ?? .init(id: loadID)
    loadTransition?.id = loadID
    loadTransition?.loadingEpisodeID = episodeID
    loadTransition?.playbackRequests = nil
    loadTask?.cancel()
    return loadID
  }

  private func claimFinalization(
    of episodeID: Episode.ID,
    onDeckID: Episode.ID?
  ) -> UUID? {
    // Another episode's load replaces this one, but this one's own load or failure
    // recovery ends with it.
    let ownsTransition =
      loadTransition?.loadingEpisodeID == episodeID || isRecoveringFromFailure(episodeID)
    guard episodeID == onDeckID, loadTransition == nil || ownsTransition else { return nil }
    let finalizationID = claimLoadTransition(for: nil)
    // A play or pause during that load doesn't carry over to the next episode.
    loadTransition?.playback = .automatic
    return finalizationID
  }

  private func performLoad(
    _ incoming: PodcastEpisode,
    loadID: UUID,
    requestID: UUID
  ) async throws -> Bool {
    let transition = loadTransition
    let outgoing = sharedState.onDeck
    let isOnDeckRecovery = onDeckRecoveryEpisodeID == incoming.id
    let isMediaServicesRecovery =
      if case .awaitingUserAction(incoming.id, .mediaServicesReset, _) = onDeckRecoveryState {
        true
      } else {
        false
      }
    let isPlaybackFailureRecovery =
      playbackFailureRecovery?.episodeID == incoming.id
      && playbackFailureRecovery?.requestID == requestID
    // A recovery reload continues the same playback instead of starting a new one.
    let continuesPlayback = isMediaServicesRecovery || isPlaybackFailureRecovery

    if let outgoing, outgoing.id == incoming.id, !isOnDeckRecovery {
      try requireLoadTransitionOwnership(loadID)
      Self.log.debug("performLoad: ignoring \(incoming.toString), already loaded")
      return false
    }

    let outgoingEpisodeID: Episode.ID? =
      if let outgoing {
        outgoing.id
      } else if let currentEpisodeID = sharedState.currentEpisodeID,
        currentEpisodeID != incoming.id
      {
        currentEpisodeID
      } else {
        nil
      }

    let loadStart = Date()
    let outgoingDescription =
      if let outgoing {
        outgoing.toString
      } else if let outgoingEpisodeID {
        "persisted episode \(outgoingEpisodeID)"
      } else {
        "nil"
      }
    Self.log.info(
      """
      performLoad: starting
        incoming: \(incoming.toString)
        outgoing: \(outgoingDescription)
      """
    )

    var phaseStart = Date()
    Self.log.debug("performLoad: configuring audio session")
    let audioSessionConfigured = await Self.configureAudioSession()
    Self.log.debug(
      """
      performLoad: configured audio session result=\(audioSessionConfigured) \
      in \(Date().timeIntervalSince(phaseStart)) seconds
      """
    )
    guard audioSessionConfigured else { return false }
    try requireLoadTransitionOwnership(loadID)

    phaseStart = Date()
    Self.log.debug("performLoad: activating audio session")
    guard try activateAudioSessionForLoad() else { return false }
    try markAudioSessionOwned(by: loadID)
    Self.log.debug(
      "performLoad: activated audio session in \(Date().timeIntervalSince(phaseStart)) seconds"
    )

    try requireLoadTransitionOwnership(loadID)
    loadTransition?.state = .ownsPlaybackState
    do {
      // Do not mutate playback state until the audio session is ready. A
      // background activation can be rejected while another app is playing.
      phaseStart = Date()
      Self.log.debug("performLoad: removing player observers")
      await podAVPlayer.removeObservers()
      try requireLoadTransitionOwnership(loadID)
      Self.log.debug(
        "performLoad: removed player observers in \(Date().timeIntervalSince(phaseStart)) seconds"
      )

      if sharedState.stopAfterCurrentEpisode && !continuesPlayback {
        Self.log.debug("performLoad: new episode starting, clearing stopAfterCurrentEpisode")
        sharedState.setStopAfterCurrentEpisode(false)
      }

      setStatus(.loading(incoming.episode.title))

      phaseStart = Date()
      Self.log.debug("performLoad: clearing onDeck")
      if !continuesPlayback { sharedState.clearTemporarySilenceState() }
      try await clearOnDeck(ownedBy: loadID)
      Self.log.debug(
        "performLoad: cleared onDeck in \(Date().timeIntervalSince(phaseStart)) seconds"
      )

      if let outgoingEpisodeID, transition?.finishedIDs.contains(outgoingEpisodeID) != true {
        let restoreStart = Date()
        Self.log.debug("performLoad: restoring outgoing episode to queue: \(outgoingDescription)")
        await Task { [weak self, transition] in
          guard let self else { return }
          do {
            try await self.queue.unshift(outgoingEpisodeID)
            if transition?.finishedIDs.contains(outgoingEpisodeID) == true {
              await self.cleanUpAfterLoadSuccess(outgoingEpisodeID)
              return
            }
            Self.log.debug(
              "performLoad: restored outgoing episode in \(Date().timeIntervalSince(restoreStart)) seconds: \(outgoingDescription)"
            )
          } catch {
            Self.log.caughtError(
              "performLoad: failed to unshift outgoing episode \(outgoingDescription)",
              error
            )
          }
        }
        .value
      } else {
        Self.log.debug("performLoad: no unfinished outgoing episode to restore")
      }

      try requireLoadTransitionOwnership(loadID)

      phaseStart = Date()
      Self.log.debug("performLoad: setting playback rate")
      let rate: Float =
        if let recoveryRate = onDeckRecoveryRate(for: incoming) {
          recoveryRate
        } else if isPlaybackFailureRecovery {
          await podAVPlayer.selectedRate
        } else {
          defaultRate(for: incoming)
        }
      sharedState.setPlayRate(rate)
      await podAVPlayer.setRate(rate)
      try requireLoadTransitionOwnership(loadID)
      Self.log.debug(
        "performLoad: set playback rate in \(Date().timeIntervalSince(phaseStart)) seconds"
      )

      phaseStart = Date()
      Self.log.debug("performLoad: loading player item")
      let mediaServicesResetElapsed: TimeInterval?
      if isMediaServicesRecovery, let lastMediaServicesResetAt {
        mediaServicesResetElapsed = max(
          0,
          dateProvider.now.timeIntervalSince(lastMediaServicesResetAt)
        )
      } else {
        mediaServicesResetElapsed = nil
      }
      var loaded = try await podAVPlayer.load(
        incoming,
        mediaServicesResetElapsed: mediaServicesResetElapsed
      )
      if isOnDeckRecovery { loaded = try await latestOnDeckRecoveryEpisode(loaded) }
      try requireLoadTransitionOwnership(loadID)
      Self.log.debug(
        """
        performLoad: loaded player item in \(Date().timeIntervalSince(phaseStart)) seconds
          loaded: \(loaded.toString)
        """
      )

      phaseStart = Date()
      Self.log.debug("performLoad: setting onDeck")
      try await setOnDeck(loaded, loadID: loadID)
      completeOnDeckRecovery()
      guard try shouldFinishEstablishedLoad(loadID) else { return true }
      Self.log.debug("performLoad: set onDeck in \(Date().timeIntervalSince(phaseStart)) seconds")

      phaseStart = Date()
      Self.log.debug("performLoad: cleaning up after load success")
      await cleanUpAfterLoadSuccess(incoming.id)
      guard try shouldFinishEstablishedLoad(loadID) else { return true }
      Self.log.debug(
        """
        performLoad: cleaned up after load success in \
        \(Date().timeIntervalSince(phaseStart)) seconds
        """
      )

      phaseStart = Date()
      Self.log.debug("performLoad: adding player observers")
      await podAVPlayer.addObservers()
      guard try shouldFinishEstablishedLoad(loadID) else { return true }
      let playbackStatus = await podAVPlayer.playbackStatus()
      guard try shouldFinishEstablishedLoad(loadID) else { return true }
      if let playbackStatus { setStatus(playbackStatus) }
      loadTransition?.state = .preservingPlayback
      Self.log.debug(
        """
        performLoad: completed in \(Date().timeIntervalSince(loadStart)) seconds
          addObservers: \(Date().timeIntervalSince(phaseStart)) seconds
        """
      )
      return true
    } catch {
      await Task { [weak self, outgoing, incoming] in
        guard let self else { return }

        await cleanUpAfterLoadFailure(outgoing, incoming)
      }
      .value

      throw error
    }
  }

  private func cleanUpAfterLoadSuccess(_ episodeID: Episode.ID) async {
    Self.log.debug("cleanUpAfterLoadSuccess: dequeueing episode \(episodeID)")
    do {
      try await queue.dequeue(episodeID)
    } catch {
      Self.log.caughtError(
        "cleanUpAfterLoadSuccess: failed to dequeue episode \(episodeID)",
        error
      )
    }
  }

  private func cleanUpAfterLoadFailure(
    _ outgoing: OnDeck?,
    _ incoming: PodcastEpisode
  ) async {
    let nowOnDeck = sharedState.onDeck

    Self.log.debug(
      """
      cleanUpAfterLoadFailure
        outgoing: \(String(describing: outgoing?.toString))
        incoming: \(incoming.toString)
        nowOnDeck: \(String(describing: nowOnDeck?.toString))
      """
    )

    if incoming.id != nowOnDeck?.id {
      Self.log.debug(
        """
        cleanUpAfterLoadFailure: unshifting incoming episode post failure: \
        \(incoming.toString)
        """
      )
      do {
        try await queue.unshift(incoming.id)
      } catch {
        Self.log.caughtError(
          "cleanUpAfterLoadFailure: failed to unshift incoming episode \(incoming.toString)",
          error
        )
      }
    }
  }

  private func requireLoadTransitionOwnership(_ loadID: UUID) throws {
    try Task.checkCancellation()
    guard loadTransition?.id == loadID else { throw CancellationError() }
  }

  private func shouldFinishEstablishedLoad(_ loadID: UUID) throws -> Bool {
    guard loadTransition?.id == loadID else { return false }
    try Task.checkCancellation()
    return true
  }

  private func markAudioSessionOwned(by loadID: UUID) throws {
    try requireLoadTransitionOwnership(loadID)
    guard loadTransition?.state == .preservingPlayback else { return }
    loadTransition?.state = .ownsAudioSession
  }

  private func finishLoadTransition(
    _ loadID: UUID,
    outcome: LoadTransitionOutcome
  ) async {
    guard let transition = loadTransition, transition.id == loadID else { return }

    if case .failed(let episodeID) = outcome, pendingPlaybackRequest.episodeID == episodeID {
      pendingPlaybackRequest = .none
    }

    switch outcome {
    case .succeeded:
      loadTransition = nil
      guard case .requested(let origin, let requestID) = transition.playback,
        let episodeID = transition.loadingEpisodeID
      else { return }
      await beginPlaybackRequest(
        origin: origin,
        requestID: requestID,
        episodeID: episodeID,
        snapshot: podAVPlayer.playbackSnapshot()
      )
      await fulfillPendingPlaybackRequest(preserving: requestID)
    case .didNotLoad, .failed:
      switch transition.state {
      case .preservingPlayback:
        loadTransition = nil
      case .ownsAudioSession:
        if sharedState.onDeck == nil {
          setStatus(.stopped)
        }
        loadTransition = nil
      case .ownsPlaybackState:
        do {
          try await clearOnDeck(ownedBy: loadID)
          try requireLoadTransitionOwnership(loadID)
        } catch is CancellationError {
          return
        } catch {
          Self.log.caughtError("finishLoadTransition: failed to clear playback state", error)
          return
        }
        setStatus(.stopped)
        loadTransition = nil
      case .establishedPlayback(let episodeID):
        await cleanUpAfterLoadSuccess(episodeID)
        guard loadTransition?.id == loadID else { return }
        await podAVPlayer.addObservers()
        guard loadTransition?.id == loadID else { return }
        loadTransition = nil
      }
    }
  }

  private func clearOnDeck(ownedBy loadID: UUID) async throws {
    try requireLoadTransitionOwnership(loadID)
    Self.log.debug("clearOnDeck: executing for owned load transition")
    imageFetchTask?.cancel()
    await podAVPlayer.clear()
    try requireLoadTransitionOwnership(loadID)
    NowPlayingInfo.clear()
    stateManager.clearOnDeck()
    onDeckBecameCurrentAt = nil
    Task { @MainActor in CommandCenter.updateNextTrack() }
  }

  @discardableResult
  func play(
    _ podcastEpisode: PodcastEpisode,
    origin: PlaybackRequestOrigin = .application,
    replacing revision: UUID? = nil,
    requestID: UUID = UUID()
  ) async throws -> SelectionResult {
    if let revision {
      try Task.checkCancellation()
      guard playbackRequestRevision == revision else { return .superseded }
    }
    let supersededRequest = playbackRequestRevision
    newPlaybackRequest(requestID)
    let isOnDeckRecovery = onDeckRecoveryEpisodeID == podcastEpisode.id
    pendingPlaybackRequest = .play(podcastEpisode.id)
    let loaded: Bool
    do {
      loaded = try await load(podcastEpisode, preserving: requestID, superseding: supersededRequest)
    } catch {
      guard revision != nil, playbackRequestRevision != requestID else { throw error }
      Self.log.caughtError(
        "Superseded playback request failed: episode=\(podcastEpisode.id)",
        error
      )
      return .superseded
    }
    guard playbackRequestRevision == requestID else { return .superseded }
    if isOnDeckRecovery, !loaded {
      pendingPlaybackRequest = .none
      return .unavailable
    }

    guard case .play(let pendingEpisodeID) = pendingPlaybackRequest,
      pendingEpisodeID == podcastEpisode.id,
      sharedState.onDeck?.id == podcastEpisode.id
    else { return .unavailable }
    await beginPlaybackRequest(
      origin: origin,
      requestID: requestID,
      episodeID: podcastEpisode.id,
      snapshot: podAVPlayer.playbackSnapshot()
    )
    await fulfillPendingPlaybackRequest(preserving: requestID)
    guard playbackRequestRevision == requestID else { return .superseded }
    return settledOnDeckID == podcastEpisode.id ? .ready : .unavailable
  }

  // A reload doesn't hold up the caller, so a pause that follows cancels its
  // pending play at once; the returned task ends once playback starts or settles.
  @discardableResult
  func play(origin: PlaybackRequestOrigin = .application, requestID: UUID = UUID()) async
    -> Task<Void, Never>?
  {
    // A play joins a selection whose load hasn't claimed the transition yet.
    if let lookup = onDeckRecoveryLookup, lookup.requestID == playbackRequestRevision,
      case .play(lookup.episodeID) = pendingPlaybackRequest
    {
      Self.log.debug("play: episode \(lookup.episodeID) already plays once loaded")
      return nil
    }
    // A play during a load joins the load's request instead of superseding it.
    if let loadingEpisodeID = loadTransition?.loadingEpisodeID,
      loadingEpisodeID != sharedState.onDeck?.id || loadingEpisodeID == onDeckRecoveryEpisodeID
    {
      if case .play(let pendingEpisodeID) = pendingPlaybackRequest,
        pendingEpisodeID == loadingEpisodeID
      {
        Self.log.debug("play: episode \(loadingEpisodeID) already plays once loaded")
        return nil
      }
      pendingPlaybackRequest = .play(loadingEpisodeID)
      loadTransition?.playback = .requested(origin: origin, requestID: playbackRequestRevision)
      Self.log.debug("play: playing episode \(loadingEpisodeID) once loaded")
      return nil
    }
    newPlaybackRequest(requestID)
    cancelWidgetRouteRecovery(reason: "newPlay")
    loadTransition?.playback = .automatic
    guard let episodeID = sharedState.onDeck?.id ?? sharedState.currentEpisodeID else {
      Self.log.warning("play: nothing to play")
      return nil
    }
    pendingPlaybackRequest = .play(episodeID)
    let reloads = sharedState.onDeck == nil || onDeckRecoveryEpisodeID == episodeID

    let playback = Task { [weak self] in
      guard let self,
        await reloadOnDeckRecoveryIfNeeded(for: episodeID, preserving: requestID),
        playbackRequestRevision == requestID
      else { return }

      await restorePersistedEpisodeIfNeeded(preserving: requestID)
      guard playbackRequestRevision == requestID else { return }
      await beginPlaybackRequest(
        origin: origin,
        requestID: requestID,
        episodeID: episodeID,
        snapshot: podAVPlayer.playbackSnapshot()
      )
      await fulfillPendingPlaybackRequest(preserving: requestID)
    }
    if !reloads { await playback.value }
    return playback
  }

  func pause() async {
    interruptedPlayback = .none
    await pausePlayback()
  }

  private func pausePlayback() async {
    newPlaybackRequest(UUID())
    cancelWidgetRouteRecovery(reason: "userPause")
    loadTransition?.playback = .paused
    await podAVPlayer.pause()
  }

  func stop(requestID: UUID = UUID()) async {
    newPlaybackRequest(requestID)
    cancelWidgetRouteRecovery(reason: "userStop")
    let previousLoad = loadTask
    let stopID = claimLoadTransition(for: nil)
    loadTransition?.state = .ownsPlaybackState
    // A playback-failure recovery keeps the episode's silence state for its reload.
    if playbackFailureRecovery?.requestID != requestID {
      sharedState.clearTemporarySilenceState()
    }
    clearOnDeckRecovery()
    await Task { await finishLoadTransition(stopID, outcome: .didNotLoad) }.value
    if let previousLoad, case .failure(let error) = await previousLoad.result {
      Self.log.caughtError("stop: previous load settled", error, level: .debug)
    }
  }

  func removeDeletedEpisodes(_ episodeIDs: Set<Episode.ID>) async {
    guard !episodeIDs.isEmpty else { return }
    clearOnDeckRecoveryIfDeleted(episodeIDs)
    if let episodeID = pendingPlaybackRequest.episodeID, episodeIDs.contains(episodeID) {
      pendingPlaybackRequest = .none
    }

    if let loadingEpisodeID = loadTransition?.loadingEpisodeID,
      episodeIDs.contains(loadingEpisodeID)
    {
      if case .establishedPlayback(let establishedEpisodeID) = loadTransition?.state,
        establishedEpisodeID == loadingEpisodeID
      {
        loadTransition?.state = .ownsPlaybackState
      }
      let invalidationID = claimLoadTransition(for: nil)
      await finishLoadTransition(invalidationID, outcome: .failed(loadingEpisodeID))
    }
    guard loadTransition == nil else { return }
    guard let currentEpisodeID = sharedState.onDeck?.id ?? sharedState.currentEpisodeID,
      episodeIDs.contains(currentEpisodeID)
    else { return }

    let cleanupID = claimLoadTransition(for: nil)
    loadTransition?.state = .ownsPlaybackState
    await finishLoadTransition(cleanupID, outcome: .didNotLoad)
  }

  // AVPlayer's status reflects neither pending playback nor an empty deck, so
  // app state decides those toggles.
  func toggle() async {
    interruptedPlayback = .none
    guard loadTransition == nil, !pendingPlaybackRequest.isPlay else {
      Self.log.debug("toggle: pausing pending playback")
      return await pause()
    }
    guard onDeckRecoveryEpisodeID == nil, sharedState.onDeck != nil else {
      await play()
      return
    }
    let requestID = UUID()
    newPlaybackRequest(requestID)
    cancelWidgetRouteRecovery(reason: "userToggle")
    await podAVPlayer.toggle(requestID: requestID)
  }

  // AVPlayer pauses itself for an interruption or a lost route, possibly before
  // PodHaven hears of it, so requests rather than player status decide.
  func playbackRequested() async -> Bool {
    let revision = playbackRequestRevision
    let playRequested = await podAVPlayer.playRequested(by: revision)
    switch pendingPlaybackRequest {
    case .play:
      return true
    case .none, .deferred:
      return (playRequested && playbackRequestRevision == revision)
        || (autoAdvance != nil && loadTransition?.playback != .paused)
    }
  }

  // A system or recovery pause counts as the latest request, so neither a later
  // interruption nor an item-failure recovery resumes it.
  func recordSystemPause(reason: String) {
    interruptedPlayback = .none
    newPlaybackRequest(UUID())
    Self.log.info("event=systemPause reason=\(reason)")
  }

  func beginAudioInterruption() async {
    let resumable = await playbackRequested() || interruptedPlayback == .resumable
    interruptedPlayback = resumable ? .resumable : .none
    Self.log.info("event=audioInterruptionBegan resumable=\(resumable)")
    await pausePlayback()
  }

  func endAudioInterruption(shouldResume: Bool) async {
    let resuming = shouldResume && interruptedPlayback == .resumable
    interruptedPlayback = .none
    Self.log.info("event=audioInterruptionEnded shouldResume=\(shouldResume) resuming=\(resuming)")
    guard resuming else { return }
    await play()
  }

  // A caller tracking its own playback request passes the ID that the next episode plays under.
  func finishEpisode(_ episodeID: Episode.ID? = nil, requestID: UUID? = nil) async {
    let onDeckID = sharedState.onDeck?.id
    let episodeID = episodeID ?? onDeckID
    guard let episodeID else { return }
    clearOnDeckRecovery(for: episodeID)
    Self.log.debug("finishEpisode: \(episodeID) (onDeckID: \(String(describing: onDeckID)))")
    let finalizationID = claimFinalization(of: episodeID, onDeckID: onDeckID)
    if finalizationID != nil, requestID != nil || isRecoveringFromFailure(episodeID) {
      newPlaybackRequest(requestID ?? UUID())
    }
    if finalizationID != nil,
      case .play(let pendingEpisodeID) = pendingPlaybackRequest,
      pendingEpisodeID == episodeID
    {
      pendingPlaybackRequest = .none
    }
    loadTransition?.finishedIDs.insert(episodeID)
    if episodeID == onDeckID { loadTransition?.state = .ownsPlaybackState }
    let autoAdvanceID: UUID? = if finalizationID != nil { await beginAutoAdvance() } else { nil }
    defer { settleAutoAdvanceTransition(autoAdvanceID) }
    do {
      try await repo.markFinished(episodeID, finishDate: .now)
    } catch {
      Self.log.caughtError("finishEpisode: failed to mark episode \(episodeID) finished", error)
    }
    setAutoAdvancePhase(autoAdvanceID, to: .resolvingReplacement)

    guard let finalizationID else {
      await cleanUpAfterLoadSuccess(episodeID)
      return
    }
    do {
      try requireLoadTransitionOwnership(finalizationID)
      suppressRemoteScrubCommands()
      try await clearOnDeck(ownedBy: finalizationID)
      sharedState.clearTemporarySilenceState()
      if sharedState.stopAfterCurrentEpisode {
        Self.log.debug("finishEpisode: stopAfterCurrentEpisode set, stopping instead of advancing")
        sharedState.setStopAfterCurrentEpisode(false)
        setStatus(.stopped)
        loadTransition = nil
        return
      }

      let nextEpisode = try await queue.nextEpisode
      try requireLoadTransitionOwnership(finalizationID)
      if let nextEpisode {
        Self.log.debug("next episode exists to automatically load: \(nextEpisode.toString)")
        try await advance(to: nextEpisode, autoAdvanceID: autoAdvanceID, requestID: requestID)
        return
      }

      let recommended = try await nextAutoplayRecommendation()
      try requireLoadTransitionOwnership(finalizationID)
      if let recommended {
        Self.log.debug("autoloading queue-empty recommendation: \(recommended.toString)")
        try await advance(to: recommended, autoAdvanceID: autoAdvanceID, requestID: requestID)
        return
      }
      Self.log.debug("no automatic replacement episode, stopping")
      setStatus(.stopped)
      loadTransition = nil
    } catch is CancellationError {
      if loadTransition?.id == finalizationID {
        if sharedState.onDeck == nil { setStatus(.stopped) }
        loadTransition = nil
      }
      return
    } catch {
      Self.log.caughtError("finishEpisode: failed to load next episode after \(episodeID)", error)
      if loadTransition?.id == finalizationID {
        setStatus(.stopped)
        loadTransition = nil
      } else if sharedState.onDeck == nil, loadTransition == nil {
        setStatus(.stopped)
      }
      await alert(ErrorKit.message(for: error))
    }
  }

  private func advance(
    to replacement: PodcastEpisode,
    autoAdvanceID: UUID?,
    requestID: UUID?
  ) async throws {
    let requestID = requestID ?? UUID()
    setAutoAdvancePhase(autoAdvanceID, to: .loading(replacement.id))
    let transition = loadTransition
    let supersededRequest = playbackRequestRevision
    newPlaybackRequest(requestID)
    // A deferred selection here is newer than this load, so the replacement waits.
    guard
      try await load(replacement, preserving: requestID, superseding: supersededRequest),
      settledOnDeckID == replacement.id, case .none = pendingPlaybackRequest
    else { return }
    if case .paused = transition?.playback {
      Self.log.debug("advance: leaving \(replacement.toString) paused after a pause request")
      return
    }
    setAutoAdvancePhase(autoAdvanceID, to: .awaitingPlayback(requestID))
    // A player that kept its rate starts the replacement while it loads.
    settleAutoAdvancePlayback(sharedState.playbackStatus)
    await play(requestID: requestID)
  }

  // MARK: - Remote Scrub Suppression

  // Temporarily suppress remote scrub commands after episode transitions.
  // iOS may deliver stale scrub events from the finished episode's gesture
  // with the NEW episode's ID (captured at delivery time, not gesture time),
  // bypassing the episodeID guard.
  private func suppressRemoteScrubCommands() {
    restartScrubCommandsTask?.cancel()
    ignoreRemoteScrubCommands = true
    Self.log.debug("suppressing remote scrubs for \(remoteScrubSuppressionDuration)")
    restartScrubCommandsTask = Task { [weak self] in
      guard let self else { return }
      try await sleeper.sleep(for: remoteScrubSuppressionDuration)
      try Task.checkCancellation()
      ignoreRemoteScrubCommands = false
      Self.log.debug("re-enabling remote scrubs after suppression window")
    }
  }

  // MARK: - State Management

  private func setOnDeck(_ podcastEpisode: PodcastEpisode, loadID: UUID) async throws {
    try requireLoadTransitionOwnership(loadID)
    Self.log.debug("setOnDeck: \(podcastEpisode.toString)")

    NowPlayingInfo.setOnDeck(podcastEpisode)
    stateManager.setOnDeck(podcastEpisode)
    loadTransition?.state = .establishedPlayback(podcastEpisode.id)
    onDeckBecameCurrentAt = Date()
    Task { @MainActor in CommandCenter.updateNextTrack() }
    fetchImage(for: podcastEpisode)

    if podcastEpisode.episode.currentTime != CMTime.zero {
      Self.log.debug(
        """
        setOnDeck: Seeking \(podcastEpisode.toString), to \
        currentTime: \(podcastEpisode.episode.currentTime)
        """
      )
      await seek(to: podcastEpisode.episode.currentTime)
    } else {
      setCurrentTime(.zero)
    }
  }

  func setCurrentTime(_ currentTime: CMTime) {
    let now = Date()
    if now.timeIntervalSince(lastLoggedTime) >= 10 {
      lastLoggedTime = now
      Self.log.debug("setCurrentTime: \(currentTime)")
    }
    stateManager.setCurrentTime(currentTime)

    // Periodically anchor lock-screen elapsed time because system extrapolation can drift.
    if abs(currentTime.seconds - (lastNowPlayingElapsedWrite ?? .zero).seconds) >= 3.0 {
      lastNowPlayingElapsedWrite = currentTime
      NowPlayingInfo.setCurrentTime(currentTime)
    }
  }

}
