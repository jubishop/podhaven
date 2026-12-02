// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import Foundation
import Logging
import Tagged

extension Container {
  @MainActor var podAVPlayer: Factory<PodAVPlayer> {
    Factory(self) { PodAVPlayer() }.scope(.cached)
  }

  var loadEpisodeAsset: Factory<(@concurrent (_ url: URL) async throws -> EpisodeAsset)> {
    Factory(self) {
      { @concurrent url in
        let asset = AVURLAsset(url: url)
        let (isPlayable, duration) = try await asset.load(.isPlayable, .duration)
        return await EpisodeAsset(
          isPlayable: isPlayable,
          duration: duration,
          playerItemFactory: { AVPlayerItem(asset: asset) }
        )
      }
    }
  }
}

enum PodAVPlayerError: Error, LocalizedError {
  case notPlayable(Episode.ID, details: String)
  case cachedAssetUnavailable(Episode.ID, details: String)
  case episodeNotFoundAfterUpdate(Episode.ID, details: String)

  var errorDescription: String? {
    switch self {
    case .notPlayable(let id, let details):
      return "Episode \(id) media is not playable\n\(details)"
    case .cachedAssetUnavailable(let id, let details):
      return "Episode \(id) cached asset is unavailable\n\(details)"
    case .episodeNotFoundAfterUpdate(let id, let details):
      return "Episode \(id) not found after duration update\n\(details)"
    }
  }
}

struct PodAVPlayerEventSource: Equatable, Sendable {
  let episodeID: Episode.ID
  let itemIdentity: ObjectIdentifier
  let generation: UUID
}

struct PodAVPlayerEvent<Value: Sendable>: Sendable {
  let source: PodAVPlayerEventSource
  let value: Value
}

// AVPlayer clears its waiting reason once it stops waiting, so read it with the status.
struct PodAVPlayerControlStatus: Sendable {
  let status: PlaybackStatus
  let waitingReason: AVPlayer.WaitingReason?
}

enum PodAVPlayerItemStatus: Equatable, Sendable {
  enum Failure: Equatable, Sendable {
    case mediaServicesWereReset
    case other
  }

  case failed(Failure)
  case readyToPlay
  case unknown
}

struct PodAVPlayerPlaybackSnapshot {
  let currentTime: CMTime
  let episodeID: Episode.ID?
  let isFromCache: Bool
  let itemStatus: AVPlayerItem.Status?
  let source: PodAVPlayerEventSource?
  let status: PlaybackStatus?
  let waitingReason: String?
}

@MainActor class PodAVPlayer {
  enum AssetLoadMode {
    case cacheOrRemote
    case cacheOnly
  }

  private enum EpisodeAssetSource: String {
    case cache
    case remote
  }

  private enum PlaybackTickSave {
    case idle
    case saving
  }

  @DynamicInjected(\.avPlayer) var avPlayer
  @DynamicInjected(\.cacheFileStore) private var cacheFileStore
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.loadEpisodeAsset) private var loadEpisodeAsset
  @DynamicInjected(\.longLivedTasks) private var longLivedTasks
  @DynamicInjected(\.notifications) private var notifications
  @DynamicInjected(\.repo) private var repo

  // Cadence at which playback ticks reach the database. Downstream consumers
  // (notably `PlaybackCoverage`'s bitmap) align their chunk width to this
  // value so each tick lands on a chunk boundary.
  nonisolated static let playbackTickSeconds: Int = 3

  nonisolated static let log = Log.as(LogSubsystem.Play.avPlayer)

  // MARK: - State Management

  var episodeID: Episode.ID?
  var eventSource: PodAVPlayerEventSource?
  private(set) var playbackRequestID: UUID?
  private var lastDatabaseUpdateTime: CMTime?
  // Renewed when playback moves to a new position, so a save that started
  // earlier can't move `lastDatabaseUpdateTime` back when it finishes.
  private var databaseUpdateEpoch = UUID()
  private var playbackTickSave = PlaybackTickSave.idle
  var latestSeekID: UUID?
  // Until a manual seek lands, its target stands in for the player's time.
  private var pendingSeekTarget: (seekID: UUID, time: CMTime)?
  var silenceState = SilencePlaybackState()
  var selectedRate: Float = 1

  private var playingFromCache: Bool {
    guard let urlAsset = avPlayer.current?.asset as? AVURLAsset
    else { return false }
    return urlAsset.url.isFileURL
  }

  let currentTimeStream: AsyncStream<PodAVPlayerEvent<CMTime>>
  let itemStatusStream: AsyncStream<PodAVPlayerEvent<PodAVPlayerItemStatus>>
  let controlStatusStream: AsyncStream<PodAVPlayerEvent<PodAVPlayerControlStatus>>
  let rateStream: AsyncStream<PodAVPlayerEvent<Float>>
  let didPlayToEndStream: AsyncStream<PodAVPlayerEventSource>

  let currentTimeContinuation: AsyncStream<PodAVPlayerEvent<CMTime>>.Continuation
  private let itemStatusContinuation:
    AsyncStream<PodAVPlayerEvent<PodAVPlayerItemStatus>>.Continuation
  private let controlStatusContinuation:
    AsyncStream<PodAVPlayerEvent<PodAVPlayerControlStatus>>.Continuation
  private let rateContinuation: AsyncStream<PodAVPlayerEvent<Float>>.Continuation
  private let didPlayToEndContinuation: AsyncStream<PodAVPlayerEventSource>.Continuation

  var periodicTimeObservation: (observer: Any, player: any AVPlayable)?
  private var itemStatusObserver: NSKeyValueObservation?
  private var timeControlStatusObserver: NSKeyValueObservation?
  private var rateObserver: NSKeyValueObservation?
  private var didPlayToEndTask: Task<Void, Never>?

  // MARK: - Initialization

  fileprivate init() {
    (currentTimeStream, currentTimeContinuation) = AsyncStream.makeStream(
      of: PodAVPlayerEvent<CMTime>.self
    )
    (itemStatusStream, itemStatusContinuation) = AsyncStream.makeStream(
      of: PodAVPlayerEvent<PodAVPlayerItemStatus>.self
    )
    (controlStatusStream, controlStatusContinuation) = AsyncStream.makeStream(
      of: PodAVPlayerEvent<PodAVPlayerControlStatus>.self
    )
    (rateStream, rateContinuation) = AsyncStream.makeStream(
      of: PodAVPlayerEvent<Float>.self
    )
    (didPlayToEndStream, didPlayToEndContinuation) = AsyncStream.makeStream(
      of: PodAVPlayerEventSource.self
    )
  }

  // MARK: - Loading

  func load(
    _ podcastEpisode: PodcastEpisode,
    mediaServicesResetElapsed: TimeInterval? = nil
  ) async throws -> PodcastEpisode {
    Self.log.debug("load: \(podcastEpisode.toString)")

    let (podcastEpisode, playableItem, content) = try await loadAsset(
      for: podcastEpisode,
      mode: .cacheOrRemote,
      mediaServicesResetElapsed: mediaServicesResetElapsed
    )
    try Task.checkCancellation()
    resetDatabaseUpdateTime(to: podcastEpisode.currentTime)
    bind(playableItem, to: podcastEpisode.id, content: content)

    return podcastEpisode
  }

  func bind(
    _ playableItem: any AVPlayableItem,
    to episodeID: Episode.ID,
    content: CachedAudioContent?
  ) {
    self.episodeID = episodeID
    silenceState.content = content
    silenceState.map = nil
    silenceState.consumedInterval = nil
    eventSource = PodAVPlayerEventSource(
      episodeID: episodeID,
      itemIdentity: ObjectIdentifier(playableItem),
      generation: UUID()
    )
    avPlayer.replaceCurrent(with: playableItem)
  }

  func loadAsset(
    for podcastEpisode: PodcastEpisode,
    mode: AssetLoadMode,
    mediaServicesResetElapsed: TimeInterval?
  ) async throws
    -> (
      podcastEpisode: PodcastEpisode, playableItem: any AVPlayableItem, content: CachedAudioContent?
    )
  {
    Self.log.debug("loadAsset: \(podcastEpisode.toString)")

    let episodeAsset: EpisodeAsset = try await performLoadAsset(
      for: podcastEpisode,
      mode: mode,
      mediaServicesResetElapsed: mediaServicesResetElapsed
    )

    guard episodeAsset.isPlayable else {
      throw PodAVPlayerError.notPlayable(
        podcastEpisode.id,
        details:
          """
          PodcastEpisode: 
            \(podcastEpisode.toString), 
            MediaGUID: \(podcastEpisode.episode.unsaved.id)
          """
      )
    }

    if let duration = episodeAsset.duration {
      try await repo.updateDuration(podcastEpisode.id, duration: duration)
    } else {
      Self.log.debug("loadAsset: asset has no known duration; keeping the stored one")
    }
    guard let updatedPodcastEpisode = try await repo.podcastEpisode(podcastEpisode.id) else {
      throw PodAVPlayerError.episodeNotFoundAfterUpdate(
        podcastEpisode.id,
        details: "PodcastEpisode: \(podcastEpisode.toString)"
      )
    }

    return (updatedPodcastEpisode, episodeAsset.playerItem(), episodeAsset.cacheContent)
  }
  private func performLoadAsset(
    for podcastEpisode: PodcastEpisode,
    mode: AssetLoadMode,
    mediaServicesResetElapsed: TimeInterval?
  ) async throws
    -> EpisodeAsset
  {
    func loadRemoteAsset(instead reason: String) async throws -> EpisodeAsset {
      switch mode {
      case .cacheOrRemote:
        Self.log.debug("performLoadAsset: loading from remote (\(reason))")
        return try await performEpisodeAssetLoad(
          from: podcastEpisode.episode.mediaURL.rawValue,
          source: .remote,
          episodeID: podcastEpisode.id,
          mediaServicesResetElapsed: mediaServicesResetElapsed
        )
      case .cacheOnly:
        throw PodAVPlayerError.cachedAssetUnavailable(podcastEpisode.id, details: reason)
      }
    }

    guard let cachedURL = podcastEpisode.episode.cachedURL else {
      return try await loadRemoteAsset(instead: "no cache")
    }
    if !(await permitsAutomaticCacheReplacement(podcastEpisode)) {
      return try await loadRemoteAsset(instead: "cache replacement not permitted")
    }
    do {
      Self.log.debug("performLoadAsset: loading from cache: \(cachedURL)")
      var content: CachedAudioContent?
      do {
        content = try await Container.shared.silenceStore()
          .content(for: cachedURL.lastPathComponent)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        Self.log.caughtError(
          "Silence metadata unavailable; keeping ordinary cached playback",
          error
        )
      }
      var loaded = try await performEpisodeAssetLoad(
        from: cachedURL.rawValue,
        source: .cache,
        episodeID: podcastEpisode.id,
        mediaServicesResetElapsed: mediaServicesResetElapsed
      )
      guard loaded.isPlayable else {
        throw PodAVPlayerError.notPlayable(
          podcastEpisode.id,
          details: "CachedURL: \(cachedURL)"
        )
      }
      if let content {
        do {
          if try await Container.shared.silenceStore().isCurrent(content) {
            loaded.cacheContent = content
          }
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          Self.log.caughtError(
            "Silence identity validation unavailable; keeping ordinary playback",
            error
          )
        }
      }
      return loaded
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      try Task.checkCancellation()
      let fallback =
        switch mode {
        case .cacheOrRemote: "falling back to remote"
        case .cacheOnly: "skipping the remote fallback"
        }
      if Self.isBadCachedContent(error) {
        Self.log.caughtError(
          "performLoadAsset: cached file is unplayable, discarding it and \(fallback)",
          error,
          level: .warning
        )
        do {
          try await cacheFileStore.discardInvalidFile(
            for: podcastEpisode.id,
            cachedFilename: cachedURL.lastPathComponent
          )
        } catch {
          Self.log.caughtError(
            "performLoadAsset: failed to discard invalid cache for \(podcastEpisode.toString)",
            error
          )
        }
        do {
          try await cacheManager.downloadToCache(for: podcastEpisode.id)
          Self.log.info(
            "performLoadAsset: re-queued cache download for \(podcastEpisode.toString)"
          )
        } catch {
          Self.log.caughtError(
            "performLoadAsset: failed to re-queue cache download for \(podcastEpisode.toString)",
            error
          )
        }
      } else {
        Self.log.caughtError(
          "performLoadAsset: cache load failed, keeping cached file and \(fallback)",
          error,
          level: .warning
        )
      }
      return try await loadRemoteAsset(instead: "cached load failed")
    }
  }

  private static let badContentErrorCodes: Set<Int> = [
    AVError.Code.decodeFailed.rawValue,
    AVError.Code.failedToParse.rawValue,
    AVError.Code.fileFailedToParse.rawValue,
    AVError.Code.fileFormatNotRecognized.rawValue,
    AVError.Code.undecodableMediaData.rawValue,
  ]

  private static func isBadCachedContent(_ error: any Error) -> Bool {
    if case PodAVPlayerError.notPlayable = error { return true }
    if ErrorKit.isMissingFile(error) { return true }

    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain, nsError.code == URLError.Code.fileDoesNotExist.rawValue {
      return true
    }
    if nsError.domain == AVFoundationErrorDomain, badContentErrorCodes.contains(nsError.code) {
      return true
    }

    guard let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? any Error else {
      return false
    }
    return isBadCachedContent(underlying)
  }

  private func performEpisodeAssetLoad(
    from url: URL,
    source: EpisodeAssetSource,
    episodeID: Episode.ID,
    mediaServicesResetElapsed: TimeInterval?
  ) async throws -> EpisodeAsset {
    guard let mediaServicesResetElapsed else {
      return try await loadEpisodeAsset(url)
    }

    let startedAt = Date()
    Self.log.info(
      "event=mediaServicesRecoveryAssetLoad phase=started episodeID=\(episodeID) source=\(source.rawValue) resetElapsedSeconds=\(mediaServicesResetElapsed)"
    )
    do {
      let asset = try await loadEpisodeAsset(url)
      Self.log.info(
        "event=mediaServicesRecoveryAssetLoad phase=completed outcome=succeeded episodeID=\(episodeID) source=\(source.rawValue) resetElapsedSeconds=\(mediaServicesResetElapsed) durationSeconds=\(Date().timeIntervalSince(startedAt))"
      )
      return asset
    } catch {
      Self.log.caughtError(
        "event=mediaServicesRecoveryAssetLoad phase=completed outcome=failed episodeID=\(episodeID) source=\(source.rawValue) resetElapsedSeconds=\(mediaServicesResetElapsed) durationSeconds=\(Date().timeIntervalSince(startedAt))",
        error,
        level: .warning
      )
      throw error
    }
  }

  func clear() {
    Self.log.debug("clear: executing")
    removeObservers()
    episodeID = nil
    eventSource = nil
    playbackRequestID = nil
    resetDatabaseUpdateTime(to: nil)
    latestSeekID = nil
    silenceState = SilencePlaybackState()
    avPlayer.cancelPendingSeeks()
    avPlayer.replaceCurrent(with: nil)
  }

  func currentTime() -> CMTime {
    if let pendingSeekTarget, pendingSeekTarget.seekID == latestSeekID {
      return pendingSeekTarget.time
    }
    return avPlayer.currentTime()
  }

  func playbackStatus() -> PlaybackStatus? {
    PlaybackStatus(avPlayer.timeControlStatus)
  }

  func playbackSnapshot() -> PodAVPlayerPlaybackSnapshot {
    PodAVPlayerPlaybackSnapshot(
      currentTime: avPlayer.currentTime(),
      episodeID: episodeID,
      isFromCache: playingFromCache,
      itemStatus: avPlayer.current?.status,
      source: eventSource,
      status: PlaybackStatus(avPlayer.timeControlStatus),
      waitingReason: avPlayer.reasonForWaitingToPlay?.rawValue
    )
  }

  func isCurrentItem(_ item: AVPlayerItem?) -> Bool {
    guard let item, let current = avPlayer.current as? AVPlayerItem
    else { return false }
    return item === current
  }

  func failurePlaybackRequest(for item: AVPlayerItem?) -> UUID? {
    guard isCurrentItem(item) else { return nil }
    return playbackRequestID
  }

  func playRequested(by requestID: UUID) -> Bool {
    playbackRequestID == requestID
  }

  func transferPlaybackRequest(from supersededIDs: Set<UUID>, to requestID: UUID) {
    guard let playbackRequestID, supersededIDs.contains(playbackRequestID) else { return }
    self.playbackRequestID = requestID
  }

  func isCurrent(_ source: PodAVPlayerEventSource) -> Bool {
    guard eventSource == source, let currentItem = avPlayer.current else { return false }
    return ObjectIdentifier(currentItem) == source.itemIdentity
  }

  // Swap to cached version if available. Returns whether a swap occurred.
  // Note: We don't bother throwing here, just return false for any failure.
  @discardableResult
  private func swapToCached(from source: PodAVPlayerEventSource) async -> Bool {
    guard isCurrent(source), !playingFromCache else { return false }
    let episodeID = source.episodeID
    let startingSeekID = latestSeekID

    let podcastEpisode: PodcastEpisode
    do {
      guard let fetched = try await repo.podcastEpisode(episodeID) else { return false }
      podcastEpisode = fetched
    } catch {
      Self.log.caughtError(
        "swapToCached: failed to fetch episode \(episodeID)",
        error
      )
      return false
    }
    guard isCurrent(source), latestSeekID == startingSeekID else {
      Self.log.debug("swapToCached: source retired while fetching episode \(episodeID)")
      return false
    }

    guard podcastEpisode.episode.cachedURL != nil else { return false }
    if !(await permitsAutomaticCacheReplacement(podcastEpisode)) { return false }

    let episodeAsset: EpisodeAsset
    do {
      episodeAsset = try await performLoadAsset(
        for: podcastEpisode,
        mode: .cacheOnly,
        mediaServicesResetElapsed: nil
      )
    } catch PodAVPlayerError.cachedAssetUnavailable(_, let details) {
      Self.log.debug(
        "swapToCached: keeping active stream because the cached asset is unavailable (\(details))"
      )
      return false
    } catch {
      Self.log.caughtError(
        "swapToCached: failed to load cached asset for \(podcastEpisode.toString)",
        error
      )
      return false
    }
    guard isCurrent(source), latestSeekID == startingSeekID else {
      Self.log.debug("swapToCached: source retired while loading cached item for \(episodeID)")
      return false
    }

    removeObservers()
    bind(episodeAsset.playerItem(), to: episodeID, content: episodeAsset.cacheContent)
    addObservers()
    Self.log.info("swapToCached: swapped to cached version")
    // Saved after the swap, so a busy database writer can't hold back a seek.
    if let duration = episodeAsset.duration {
      Task { [repo] in
        do {
          try await repo.updateDuration(episodeID, duration: duration)
        } catch {
          Self.log.caughtError(
            "swapToCached: failed to save duration \(duration) for episode \(episodeID)",
            error
          )
        }
      }
    }
    return true
  }

  // MARK: - Playback Controls

  func play(requestID: UUID, ifCurrent source: PodAVPlayerEventSource)
    -> PodAVPlayerPlaybackSnapshot?
  {
    guard !Task.isCancelled,
      Container.shared.playManager().playbackRequestRevision == requestID,
      isCurrent(source)
    else { return nil }
    play(requestID: requestID)
    return playbackSnapshot()
  }

  func play(requestID: UUID) {
    playbackRequestID = requestID
    Self.log.debug("play: executing (fromCache: \(playingFromCache))")
    if silenceState.replacementIntent != nil {
      silenceState.replacementIntent = .playing
      return
    }
    avPlayer.play()
  }

  func pause(requestID: UUID, ifCurrent source: PodAVPlayerEventSource) async -> Bool {
    guard !Task.isCancelled,
      Container.shared.playManager().playbackRequestRevision == requestID,
      isCurrent(source)
    else { return false }
    await pause()
    return !Task.isCancelled
      && Container.shared.playManager().playbackRequestRevision == requestID
      && isCurrent(source)
  }

  func pause() async {
    Self.log.debug("pause: executing")
    if silenceState.replacementIntent != nil { silenceState.replacementIntent = .paused }
    if silenceState.pending != .replacement { cancelAutomaticSilenceWork() }
    avPlayer.pause()
    await savePosition()
  }

  func savePosition() async {
    guard silenceState.replacementIntent == nil else { return }
    await saveCurrentTime(avPlayer.currentTime())
  }

  func toggle(requestID: UUID) async {
    guard
      let currentStatus = silenceState.replacementIntent
        ?? PlaybackStatus(avPlayer.timeControlStatus)
    else {
      Self.log.warning(
        "toggle: ignoring unknown time control status \(avPlayer.timeControlStatus.rawValue)"
      )
      return
    }
    Self.log.debug("toggle: executing (current status: \(currentStatus))")

    switch currentStatus {
    case .paused:
      play(requestID: requestID)
    case .playing, .waiting:
      await pause()
    case .loading, .stopped:
      Self.log.warning("Calling toggle when current status is: \(currentStatus)")
    }
  }

  func setRate(_ rate: Float) {
    Self.log.debug("setRate: \(rate)")

    selectedRate = rate
    refreshSilenceBoundary()
    avPlayer.setDefaultRate(rate)
    if avPlayer.timeControlStatus != .paused {
      Self.log.debug("Setting rate because timeControlStatus is: \(avPlayer.timeControlStatus)")
      avPlayer.setRate(rate)
    }
  }

  // MARK: - Seeking

  func seek(to time: CMTime) async {
    Self.log.debug("seek: \(time)")
    guard let seekingEpisodeID = episodeID else {
      Self.log.debug("seek: ignored with no episode")
      return
    }

    guard let seekingSource = eventSource else { return }
    let seekID = UUID()
    cancelAutomaticSilenceWork()
    latestSeekID = seekID
    pendingSeekTarget = (seekID, time)
    silenceState.consumedInterval = nil
    // Publish before the cache swap, so its loading can't hold back the target.
    currentTimeContinuation.yield(PodAVPlayerEvent(source: seekingSource, value: time))
    await swapToCached(from: seekingSource)
    guard latestSeekID == seekID, episodeID == seekingEpisodeID else { return }
    guard let eventSource else { return }

    removePeriodicTimeObserver()
    if eventSource != seekingSource {
      currentTimeContinuation.yield(PodAVPlayerEvent(source: eventSource, value: time))
    }

    avPlayer.seek(to: time) { [weak self, eventSource, seekID] completed in
      Task { @MainActor [weak self] in
        guard let self, self.latestSeekID == seekID, self.isCurrent(eventSource) else { return }
        let actual = self.avPlayer.currentTime()
        self.resumeTimeUpdates(landedAt: actual, source: eventSource)
        self.finishSilenceReplacementIntent()
        self.refreshSilenceBoundary()
        await self.saveCurrentTime(actual)
        guard completed, self.isCurrent(eventSource) else { return }
        await self.shortenSilenceIfNeeded()
      }
    }
  }

  func resumeTimeUpdates(landedAt time: CMTime, source: PodAVPlayerEventSource) {
    latestSeekID = nil
    resetDatabaseUpdateTime(to: time)
    currentTimeContinuation.yield(PodAVPlayerEvent(source: source, value: time))
    addPeriodicTimeObserver()
  }

  func resetDatabaseUpdateTime(to time: CMTime?) {
    lastDatabaseUpdateTime = time
    databaseUpdateEpoch = UUID()
  }

  func saveCurrentTime(_ currentTime: CMTime) async {
    guard let episodeID else {
      Self.log.debug("Setting current time on nil player item with CMTime: \(currentTime)")
      return
    }

    let epoch = databaseUpdateEpoch
    do {
      try await repo.updateCurrentTime(episodeID, currentTime: currentTime)
      guard self.episodeID == episodeID, databaseUpdateEpoch == epoch else { return }
      lastDatabaseUpdateTime = currentTime
      Self.log.trace("saveCurrentTime: saved \(currentTime) for \(episodeID)")
    } catch {
      Self.log.caughtError(
        "saveCurrentTime: failed to save time \(currentTime) for episode \(episodeID)",
        error
      )
    }
  }

  // Seek and pause stay on `saveCurrentTime` — they don't represent content
  // the user actually heard, so the bitmap and `lastPlayedDate` shouldn't grow.
  @discardableResult
  func savePlaybackTick(_ currentTime: CMTime, episodeID: Episode.ID) async -> Bool {
    guard self.episodeID == episodeID else { return false }
    let playedFrom = lastDatabaseUpdateTime ?? currentTime
    let epoch = databaseUpdateEpoch
    do {
      try await repo.updatePlayback(
        episodeID,
        currentTime: currentTime,
        playedFrom: playedFrom,
        now: Date()
      )
      guard self.episodeID == episodeID else { return false }
      if databaseUpdateEpoch == epoch { lastDatabaseUpdateTime = currentTime }
      Self.log.trace(
        "savePlaybackTick: saved \(currentTime) (from \(playedFrom)) for \(episodeID)"
      )
      return true
    } catch {
      Self.log.caughtError(
        "savePlaybackTick: failed to save \(currentTime) for episode \(episodeID)",
        error
      )
      return false
    }
  }

  // MARK: - Change Handlers

  private func handleCurrentTimeChange(
    _ currentTime: CMTime,
    source: PodAVPlayerEventSource
  ) async {
    guard isCurrent(source), publishesTimeUpdates else { return }
    if await shortenSilenceIfNeeded() { return }
    guard isCurrent(source), publishesTimeUpdates else { return }

    // Publish before saving so a busy database writer can't hold back time updates.
    Self.log.trace("handleCurrentTimeChange to: \(currentTime) for \(source.episodeID)")
    currentTimeContinuation.yield(PodAVPlayerEvent(source: source, value: currentTime))

    // A pending cut saves the audio heard before it. `abs` guards against any
    // future path that moves time backward without routing through `seek(to:)`
    // (which resets `lastDatabaseUpdateTime`).
    guard latestSeekID == nil, playbackTickSave == .idle,
      abs(currentTime.seconds - (lastDatabaseUpdateTime ?? .zero).seconds)
        >= Double(Self.playbackTickSeconds)
    else { return }

    playbackTickSave = .saving
    await savePlaybackTick(currentTime, episodeID: source.episodeID)
    playbackTickSave = .idle
  }

  // Until its seek starts, a pending cut leaves the audio before it playing.
  private var publishesTimeUpdates: Bool {
    latestSeekID == nil || silenceState.pending == .cut
  }

  // MARK: - Transient State Tracking

  func addObservers() {
    addItemStatusObserver()
    addPeriodicTimeObserver()
    addTimeControlStatusObserver()
    addRateObserver()
    addDidPlayToEndObserver()
    startSilenceObservation()
  }

  func removeObservers() {
    stopSilenceObservation()
    removeItemStatusObserver()
    removePeriodicTimeObserver()
    removeTimeControlStatusObserver()
    removeRateObserver()
    removeDidPlayToEndObserver()
  }

  private func addItemStatusObserver() {
    guard itemStatusObserver == nil else { return }

    guard let currentItem = avPlayer.current, let eventSource else { return }
    itemStatusObserver = currentItem.observeStatus(options: [.initial, .new]) {
      [weak self, eventSource] status, error in
      guard let self else { return }

      let itemStatus: PodAVPlayerItemStatus
      switch status {
      case .unknown:
        Self.log.debug("AVPlayerItem status: unknown for episode \(eventSource.episodeID)")
        itemStatus = .unknown
      case .readyToPlay:
        Self.log.debug("AVPlayerItem status: readyToPlay for episode \(eventSource.episodeID)")
        itemStatus = .readyToPlay
      case .failed:
        if let error {
          Self.log.caughtError(
            "AVPlayerItem status: failed for episode \(eventSource.episodeID)",
            error
          )
          let nsError = error as NSError
          if nsError.domain == AVFoundationErrorDomain,
            nsError.code == AVError.Code.mediaServicesWereReset.rawValue
          {
            itemStatus = .failed(.mediaServicesWereReset)
          } else {
            itemStatus = .failed(.other)
          }
        } else {
          Self.log.error(
            """
            AVPlayerItem status: failed for episode \(eventSource.episodeID) \
            (no error details)
            """
          )
          itemStatus = .failed(.other)
        }
      @unknown default:
        Self.log.warning("AVPlayerItem status: unknown value (\(status.rawValue))")
        itemStatus = .unknown
      }

      itemStatusContinuation.yield(PodAVPlayerEvent(source: eventSource, value: itemStatus))
    }
  }

  func addPeriodicTimeObserver() {
    guard periodicTimeObservation == nil else { return }
    guard let eventSource else { return }

    Self.log.debug("addPeriodicTimeObserver: registering using player's internal queue")
    let observer = avPlayer.addPeriodicTimeObserver(
      forInterval: .milliseconds(250),
      queue: nil
    ) { [weak self, eventSource] currentTime in
      guard let self else { return }
      Task { [weak self, currentTime, eventSource] in
        guard let self else { return }
        await self.handleCurrentTimeChange(currentTime, source: eventSource)
      }
    }
    periodicTimeObservation = (observer, avPlayer)
  }

  private func addTimeControlStatusObserver() {
    guard timeControlStatusObserver == nil else { return }
    guard let eventSource else { return }

    timeControlStatusObserver = avPlayer.observeTimeControlStatus(options: [.initial, .new]) {
      [weak self, eventSource] status, waitingReason in
      guard let self else { return }
      guard let playbackStatus = PlaybackStatus(status) else {
        Self.log.warning("Ignoring unknown time control status \(status.rawValue)")
        return
      }
      controlStatusContinuation.yield(
        PodAVPlayerEvent(
          source: eventSource,
          value: PodAVPlayerControlStatus(status: playbackStatus, waitingReason: waitingReason)
        )
      )

      Task { @MainActor [weak self, eventSource] in
        guard let self, self.isCurrent(eventSource) else { return }
        let snapshot = playbackSnapshot()
        Self.log.debug(
          """
          event=playerTimeControlStatus episodeID=\(eventSource.episodeID) \
          playerGeneration=\(eventSource.generation) status=\(playbackStatus) \
          currentTime=\(snapshot.currentTime) itemStatus=\(String(describing: snapshot.itemStatus)) \
          cached=\(snapshot.isFromCache) \
          waitingReason=\(String(describing: waitingReason?.rawValue))
          """
        )
        if status == .playing {
          self.refreshSilenceBoundary()
          await self.shortenSilenceIfNeeded()
          return
        }
        if status == .paused {
          await self.updateSilencePlayback()
          guard avPlayer.timeControlStatus == .paused else {
            Self.log.debug("Skipping paused cache swap because playback resumed")
            return
          }
        }
        let currentTime = avPlayer.currentTime()
        if latestSeekID == nil, await swapToCached(from: eventSource) {
          avPlayer.seek(to: currentTime)
        }
      }
    }
  }

  private func addRateObserver() {
    guard rateObserver == nil else { return }
    guard let eventSource else { return }

    rateObserver = avPlayer.observeRate(options: [.initial, .new]) {
      [weak self, eventSource] rate in
      guard let self else { return }
      Self.log.debug("rate changed: \(rate)")
      rateContinuation.yield(PodAVPlayerEvent(source: eventSource, value: rate))
    }
  }

  private func removeItemStatusObserver() {
    if itemStatusObserver != nil {
      self.itemStatusObserver = nil
    }
  }

  func removePeriodicTimeObserver() {
    if let (observer, player) = periodicTimeObservation {
      Self.log.debug("removePeriodicTimeObserver: unregistering observer")
      player.removeTimeObserver(observer)
      periodicTimeObservation = nil
    }
  }

  private func removeTimeControlStatusObserver() {
    if timeControlStatusObserver != nil {
      self.timeControlStatusObserver = nil
    }
  }

  private func removeRateObserver() {
    if rateObserver != nil {
      self.rateObserver = nil
    }
  }

  private func addDidPlayToEndObserver() {
    guard didPlayToEndTask == nil else { return }
    guard let eventSource else { return }

    didPlayToEndTask = longLivedTasks.run { @MainActor [weak self, eventSource] in
      guard let self else { return }
      for await notification in notifications(AVPlayerItem.didPlayToEndTimeNotification) {
        guard !Task.isCancelled else { return }
        guard let item = notification.object as? any AVPlayableItem else {
          Self.log.warning("Ignoring didPlayToEndTimeNotification without a player item")
          continue
        }
        guard ObjectIdentifier(item) == eventSource.itemIdentity else {
          Self.log.debug(
            """
            Ignoring didPlayToEndTimeNotification from non-current item for episode \
            \(eventSource.episodeID)
            """
          )
          continue
        }
        didPlayToEndContinuation.yield(eventSource)
      }
    }
  }

  private func removeDidPlayToEndObserver() {
    if let didPlayToEndTask {
      didPlayToEndTask.cancel()
      self.didPlayToEndTask = nil
    }
  }
}

// MARK: - PlaybackStatus + AVPlayer

extension PlaybackStatus {
  init?(_ timeControlStatus: AVPlayer.TimeControlStatus) {
    switch timeControlStatus {
    case .paused:
      self = .paused
    case .playing:
      self = .playing
    case .waitingToPlayAtSpecifiedRate:
      self = .waiting
    @unknown default:
      return nil
    }
  }
}
