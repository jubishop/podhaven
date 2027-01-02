// Copyright Justin Bishop, 2026

import CoreMedia
import FactoryKit
import Foundation
import GRDB
public import IdentifiedCollections
import Logging
public import Observation
import PodHavenKit
public import SwiftUI
public import Tagged

// Live state of `EpisodeDetailViewModel`. Transitions flow through
// `transition(to:)` so the view-facing projection (`episode`) stays in sync.
//
// - `.initial`: list-row snapshot (saved listed episode whose detail has not
//   been loaded). Promotes to `.saved` once `performAppear` finds it,
//   or causes a dismiss if the row has been deleted.
// - `.unsaved`: an episode we know about but haven't persisted; either an
//   unsaved-source displayed/listed episode or a saved episode that was
//   reverted after observation reported deletion.
// - `.saved`: a saved episode under live observation, without its transcript,
//   which has an observation of its own.
enum EpisodeDetailState: Equatable, Sendable, Stringable {
  case initial(ListedEpisode)
  case unsaved(UnsavedPodcastEpisode)
  case saved(PodcastEpisodeDetail)

  var savedDetail: PodcastEpisodeDetail? {
    guard case .saved(let detail) = self else { return nil }
    return detail
  }

  var detailContent: EpisodeDetailContent {
    switch self {
    case .initial(let listed): return EpisodeDetailContent(initial: listed)
    case .unsaved(let unsaved): return EpisodeDetailContent(loaded: unsaved)
    case .saved(let detail): return EpisodeDetailContent(loaded: detail)
    }
  }

  var mediaGUID: MediaGUID {
    switch self {
    case .initial(let listed): return listed.mediaGUID
    case .unsaved(let unsaved): return unsaved.mediaGUID
    case .saved(let detail): return detail.mediaGUID
    }
  }

  var toString: String {
    switch self {
    case .initial(let listed): return "initial(\(listed.toString))"
    case .unsaved(let unsaved): return "unsaved(\(unsaved.toString))"
    case .saved(let detail): return "saved(\(detail.toString))"
    }
  }
}

public enum EpisodeDetailDisplayedScore: Sendable {
  case recommendation(RecommendationScore)
  case similarity(Float)
  case pending
}

public enum EpisodeTranscriptDisplay: Equatable, Sendable {
  case notTranscribed
  case loading
  case decodeFailed
  case empty
  case text([TranscriptSegment])
}

public enum EpisodeTranscriptProvenance: Equatable, Sendable {
  case podcastFeed
  case onDevice

  public var label: LocalizedStringKey {
    switch self {
    case .podcastFeed: "Podcast feed transcript"
    case .onDevice: "On-device transcript"
    }
  }
}

public enum EpisodeDetailTextTab: Hashable, Sendable {
  case description
  case transcript
}

@Observable @MainActor public class EpisodeDetailViewModel {
  @ObservationIgnored @DynamicInjected(\.cacheManager) private var cacheManager
  @ObservationIgnored @DynamicInjected(\.contextualEmbedding) private var contextualEmbedding
  @ObservationIgnored @DynamicInjected(\.navigation) private var navigation
  @ObservationIgnored @DynamicInjected(\.observatory) private var observatory
  @ObservationIgnored @DynamicInjected(\.playManager) private var playManager
  @ObservationIgnored @DynamicInjected(\.queue) private var queue
  @ObservationIgnored @DynamicInjected(\.recommendationEngine) private var recommendationEngine
  @ObservationIgnored @DynamicInjected(\.recommendationRepo) private var recommendationRepo
  @ObservationIgnored @DynamicInjected(\.repo) private var repo
  @ObservationIgnored @DynamicInjected(\.sharedState) private var sharedState
  @ObservationIgnored
  private let transcriptionAvailability = Container.shared.transcriptionAvailability()
  @ObservationIgnored @DynamicInjected(\.transcriptionProcessor) private var transcriptionProcessor
  @ObservationIgnored private let transcriptionQueue = Container.shared.transcriptionQueue()

  private static let log = Log.as(LogSubsystem.EpisodesView.detail)

  // MARK: - State

  private let originTab: Navigation.Tab
  public private(set) var tags: IdentifiedArrayOf<Tag> = []
  private var score: EpisodeDetailDisplayedScore?
  public private(set) var selectedTextTab = EpisodeDetailTextTab.description

  public var episode: EpisodeDetailContent { state.detailContent }

  // MARK: - Transcript Rendering

  private enum TranscriptLoad: Equatable {
    case pending
    case loaded(EpisodeTranscript?)
  }

  // A saved episode's transcript arrives through its own observation, so the
  // episode observation never fetches the transcript JSON.
  private var savedTranscript = TranscriptLoad.pending

  private var transcriptLoad: TranscriptLoad {
    switch state {
    case .initial: return .pending
    case .unsaved(let unsaved): return .loaded(EpisodeTranscript(unsaved.unsavedEpisode))
    case .saved: return savedTranscript
    }
  }

  private var hasTranscript: Bool {
    guard case .loaded(let transcript) = transcriptLoad else { return episode.hasTranscript }
    return transcript != nil
  }

  package var decodedTranscript: Transcript? {
    guard case .loaded(let transcript?) = transcriptLoad else { return nil }
    return transcript.decoded
  }

  public var transcriptProvenance: EpisodeTranscriptProvenance? {
    guard case .loaded(let transcript?) = transcriptLoad else { return nil }
    return transcript.publisherSource == nil ? .onDevice : .podcastFeed
  }

  package private(set) var transcriptionCheckpointProgress: Double?

  public var transcriptDisplay: EpisodeTranscriptDisplay {
    switch transcriptLoad {
    case .pending:
      return episode.hasTranscript ? .loading : .notTranscribed
    case .loaded(nil):
      return .notTranscribed
    case .loaded(let transcript?):
      switch transcript.content {
      case .undecodable:
        return .decodeFailed
      case .decoded(let decoded):
        return decoded.segments.isEmpty ? .empty : .text(decoded.segments)
      }
    }
  }

  public func selectTextTab(_ tab: EpisodeDetailTextTab) {
    guard tab == .description || canShowTranscription else { return }
    selectedTextTab = tab
  }

  // MARK: - Description Rendering

  // Built off the main actor and cached so the description isn't re-parsed on
  // every body evaluation (playback ticks, score/tag updates). The view drives
  // (re)builds via `.task(id:)` keyed on the description.
  public private(set) var descriptionBlocks: [DescriptionBlock] = []
  @ObservationIgnored private var descriptionSource: String?

  public func prepareDescription(font: Font) async {
    guard let html = episode.description, !html.isEmpty else {
      descriptionBlocks = []
      descriptionSource = nil
      return
    }
    guard html != descriptionSource else { return }
    let built = await HTMLContent.descriptionBlocks(
      html: html,
      font: font,
      linkTimestamps: true
    )
    // A state transition may have swapped the description while we built.
    guard html == episode.description else { return }
    descriptionSource = html
    descriptionBlocks = built
  }

  // MARK: - Derived State

  public var atTopOfQueue: Bool {
    episode.queueOrder == 0
  }

  public var atBottomOfQueue: Bool {
    guard let queueOrder = episode.queueOrder else { return false }
    return queueOrder == sharedState.maxQueuePosition
  }

  public var isPlaying: Bool {
    guard let detail = state.savedDetail else { return false }
    return sharedState.isEpisodePlaying(detail.id)
  }

  public var canClearCache: Bool {
    episode.cacheStatus != .uncached && CacheManager.canClearCache(episode)
  }

  public var isTranscriptionAvailable: Bool {
    transcriptionAvailability.isAvailable
  }

  public var canShowTranscription: Bool {
    isTranscriptionAvailable || hasTranscript
  }

  public var canReplacePublisherTranscript: Bool {
    guard
      isTranscriptionAvailable,
      transcriptProvenance == .podcastFeed
    else {
      return false
    }
    return transcriptionStatus.canTranscribe || transcriptionStatus == .transcribed
  }

  public var transcriptionStatus: TranscriptionStatus {
    guard let episodeID = episode.episodeID else { return .none }
    let hasReadableTranscript = hasTranscript && transcriptDisplay != .decodeFailed
    return transcriptionQueue.status(
      for: episodeID,
      hasTranscript: hasReadableTranscript,
      checkpointProgress: transcriptionCheckpointProgress
    )
  }

  public var canDiscardTranscriptionProgress: Bool {
    switch transcriptionStatus {
    case .transcribing, .paused:
      return true
    case .queued, .failed:
      return transcriptionCheckpointProgress != nil
    case .none, .pausing, .discarding, .transcribed:
      return false
    }
  }

  // Hide the score once the user has rated or finished the episode: a
  // direct rating outweighs similarity-to-liked, and a finished episode
  // is itself a signal — its own score is circular.
  public var displayedScore: EpisodeDetailDisplayedScore? {
    guard episode.rating == nil, !episode.finished else { return nil }
    return score
  }

  @ObservationIgnored private var startTime: Int?

  // MARK: - Initialization

  private init(state: EpisodeDetailState, startTime: Int? = nil) {
    self.originTab = Container.shared.navigation().currentTab
    self.state = state
    self.startTime = startTime
  }

  public convenience init(episode: DisplayedEpisode, startTime: Int? = nil) {
    switch episode.source {
    case .saved(let podcastEpisode):
      self.init(state: .saved(PodcastEpisodeDetail(podcastEpisode)), startTime: startTime)
    case .unsaved(let unsavedPodcastEpisode):
      self.init(state: .unsaved(unsavedPodcastEpisode), startTime: startTime)
    }
  }

  // `similarityScore` seeds the displayed score with a value the presenting
  // list already computed, so the section renders immediately; the scoring
  // coordinator's first pass then confirms or replaces it.
  public convenience init(listedEpisode: ListedEpisode, similarityScore: Float? = nil) {
    if let unsavedPodcastEpisode = listedEpisode.unsaved {
      self.init(state: .unsaved(unsavedPodcastEpisode))
      if let similarityScore {
        score = .similarity(similarityScore)
      }
    } else {
      self.init(state: .initial(listedEpisode))
    }
  }

  // MARK: - Lifecycle

  @ObservationIgnored @DynamicInjected(\.alert) private var alert
  private(set) var state: EpisodeDetailState

  @ObservationIgnored private let lifecycle = DetailLifecycle()

  public func appear() {
    if lifecycle.appear(performAppear: { [weak self] in try await self?.performAppear() }) {
      recommendationCoordinator.cancel()
    }
  }

  public func disappear() {
    lifecycle.disappear()
    recommendationCoordinator.cancel()
  }

  private func performAppear() async throws {
    let detail: PodcastEpisodeDetail?
    switch state {
    case .saved(let saved):
      detail = try await repo.podcastEpisodeDetail(saved.id)
    case .initial(let listed):
      // `.initial` only holds saved list rows — unsaved rows route to
      // `.unsaved` at init — so its Episode.ID is always present. Resolve by it
      // so a (guid, mediaURL) shared across podcasts can't bind to another's row.
      guard let episodeID = listed.episodeID else {
        Assert.fatal("`.initial` detail seed missing Episode.ID: \(listed.toString)")
      }
      detail = try await repo.podcastEpisodeDetail(episodeID)
    case .unsaved(let unsaved):
      // Only treat as saved if this episode already exists under its own feed.
      if let podcastEpisode = try await repo.podcastEpisode(
        unsaved.mediaGUID,
        feedURL: unsaved.feedURL
      ) {
        detail = PodcastEpisodeDetail(podcastEpisode)
      } else {
        detail = nil
      }
    }
    try Task.checkCancellation()

    if let detail {
      Self.log.debug("Podcast episode: \(detail.toString) exists in db")

      transition(to: .saved(detail))
      try Task.checkCancellation()
      startObservation(detail)
    } else {
      Self.log.debug("Podcast episode: \(state.toString) does not exist in db")

      switch state {
      case .initial:
        // Saved-listed seed but the row is gone — only safe move is to
        // dismiss; the bridge can't synthesize an unsaved fallback.
        Self.log.warning("Episode no longer exists for detail hydration: \(state.toString)")
        alert("This episode is no longer available.")
        navigation.dismiss(from: originTab)
        return
      case .unsaved:
        // Already in unsaved state; nothing to revert.
        break
      case .saved(let staleDetail):
        // Saved-source seed pointing at a row that's been deleted between
        // navigation and appear; same behavior as `.initial` — dismiss.
        Self.log.warning("Saved-source seed missing from DB: \(staleDetail.toString)")
        alert("This episode is no longer available.")
        navigation.dismiss(from: originTab)
        return
      }
    }

    try Task.checkCancellation()
    startRecommendationObservation()

    if let startTime {
      try Task.checkCancellation()
      Self.log.debug("Auto-playing from startTime: \(startTime)s")
      let podcastEpisode = try await getOrCreatePodcastEpisode()
      try Task.checkCancellation()
      // Claim the start time before playback so an overlapping appear can't
      // seek again. Restore it after a failure so a later appear retries, but
      // not after newer playback superseded this load.
      self.startTime = nil
      do {
        try await loadAndPlay(podcastEpisode, seekTo: startTime)
      } catch let error as CancellationError {
        throw error
      } catch {
        self.startTime = startTime
        throw error
      }
    }
  }

  // MARK: - Public Methods

  public func playNow() {
    lifecycle.runTask("playNow: \(state.toString)") { [weak self] in
      guard let self else { return }
      let podcastEpisode = try await getOrCreatePodcastEpisode()
      try await playManager.play(podcastEpisode)
    }
  }

  public func playAt(timestamp: String) {
    guard let seconds = Timestamp.parse(timestamp) else {
      Self.log.warning("Failed to parse timestamp: \(timestamp)")
      return
    }

    lifecycle.runTask("playAt: \(state.toString) at timestamp \(timestamp)") { [weak self] in
      guard let self else { return }
      let podcastEpisode = try await getOrCreatePodcastEpisode()
      try await loadAndPlay(podcastEpisode, seekTo: seconds)
    }
  }

  public func pause() {
    guard isPlaying else { return }

    Task { [weak self] in
      guard let self else { return }
      await playManager.pause()
    }
  }

  public func addToTopOfQueue() {
    guard !atTopOfQueue else { return }

    lifecycle.runTask("addToTopOfQueue: \(state.toString)") { [weak self] in
      guard let self else { return }
      let detail = try await getOrCreateDetail()
      try await queue.unshift(detail.id)
    }
  }

  public func appendToQueue() {
    guard !atBottomOfQueue else { return }

    lifecycle.runTask("appendToQueue: \(state.toString)") { [weak self] in
      guard let self else { return }
      let detail = try await getOrCreateDetail()
      try await queue.append(detail.id)
    }
  }

  public func removeFromQueue() {
    guard episode.queued else { return }

    lifecycle.runTask("removeFromQueue: \(state.toString)") { [weak self] in
      guard let self else { return }
      let detail = try await getOrCreateDetail()
      try await queue.dequeue(detail.id)
    }
  }

  public func cacheEpisode() {
    lifecycle.runTask("cacheEpisode: \(state.toString)") { [weak self] in
      guard let self else { return }
      let detail = try await getOrCreateDetail()
      try await cacheManager.downloadToCache(for: detail.id)
    }
  }

  public func uncacheEpisode() {
    guard canClearCache else { return }

    lifecycle.runTask("uncacheEpisode: \(state.toString)") { [weak self] in
      guard let self else { return }
      let detail = try await getOrCreateDetail()
      try await repo.updateSaveInCache(detail.id, saveInCache: false)
      try await cacheManager.clearCache(for: detail.id)
    }
  }

  public func saveEpisodeInCache() {
    lifecycle.runTask("saveEpisodeInCache: \(state.toString)") { [weak self] in
      guard let self else { return }
      let detail = try await getOrCreateDetail()
      try await repo.updateSaveInCache(detail.id, saveInCache: true)
      try await cacheManager.downloadToCache(for: detail.id)
    }
  }

  public func unsaveEpisodeFromCache() {
    guard episode.saveInCache else { return }

    lifecycle.runTask("unsaveEpisodeFromCache: \(state.toString)") { [weak self] in
      guard let self else { return }
      let detail = try await getOrCreateDetail()
      try await repo.updateSaveInCache(detail.id, saveInCache: false)
    }
  }

  public func markFinished() {
    guard !episode.finished else { return }

    lifecycle.runTask("markFinished: \(state.toString)") { [weak self] in
      guard let self else { return }
      let detail = try await getOrCreateDetail()
      try await repo.markFinished(detail.id)
    }
  }

  public func rate(_ rating: EpisodeRating?) {
    guard episode.rating != rating else { return }

    lifecycle.runTask("rate: \(state.toString)") { [weak self] in
      guard let self else { return }
      let detail = try await getOrCreateDetail()
      try await repo.updateRating(detail.id, rating: rating)
    }
  }

  public func transcribe() {
    let replacesPublisherTranscript = transcriptProvenance == .podcastFeed
    guard
      isTranscriptionAvailable,
      transcriptionStatus.canTranscribe
        || (replacesPublisherTranscript && transcriptionStatus == .transcribed)
    else {
      return
    }

    Task { [weak self] in
      guard let self else { return }
      do {
        let detail = try await getOrCreateDetail()
        if replacesPublisherTranscript {
          try await transcriptionProcessor.enqueuePublisherReplacement(detail.id)
        } else {
          if transcriptDisplay == .decodeFailed {
            try await repo.updateTranscript(detail.id, transcript: nil)
          }
          try await transcriptionProcessor.enqueue(detail.id)
        }
      } catch let error as TranscriptionQueueError {
        Self.log.caughtError(
          "transcribe: \(state.toString) rejected",
          error,
          level: .notice
        )
        alert(
          title: error.alertTitle,
          ErrorKit.message(for: error)
        )
      } catch {
        Self.log.caughtError("transcribe: \(state.toString) failed", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func pauseTranscription() {
    guard
      let episodeID = episode.episodeID,
      transcriptionStatus.canPause
    else { return }
    lifecycle.runTask("pauseTranscription: \(state.toString)") { [weak self] in
      guard let self else { return }
      try await transcriptionProcessor.pause(episodeID)
    }
  }

  public func discardTranscriptionProgress() {
    guard
      let episodeID = episode.episodeID,
      canDiscardTranscriptionProgress
    else { return }
    lifecycle.runTask("discardTranscriptionProgress: \(state.toString)") { [weak self] in
      guard let self else { return }
      try await transcriptionProcessor.discardProgress(for: episodeID)
    }
  }

  public func showPodcast() {
    lifecycle.runTask("showPodcast: \(state.toString)") { [weak self] in
      guard let self else { return }
      let detail = try await getOrCreateDetail()
      navigation.showPodcast(detail.podcast)
    }
  }

  // MARK: - Tag Management

  public func addTag(_ tagID: Tag.ID) {
    guard let episodeID = episode.episodeID else {
      Self.log.warning("Cannot add tag to unsaved episode")
      return
    }

    lifecycle.runTask("addTag: \(tagID) to episode \(episodeID)") { [weak self] in
      guard let self else { return }
      try await repo.addTag(tagID, to: episodeID)
    }
  }

  public func removeTag(_ tagID: Tag.ID) {
    guard let episodeID = episode.episodeID else {
      Self.log.warning("Cannot remove tag from unsaved episode")
      return
    }

    lifecycle.runTask("removeTag: \(tagID) from episode \(episodeID)") { [weak self] in
      guard let self else { return }
      try await repo.removeTag(tagID, from: episodeID)
    }
  }

  // MARK: - Observation Management

  private enum ObservationCompletion: Sendable {
    case episode
    case transcript
    case transcriptionCheckpoint
  }

  private func startObservation(_ detail: PodcastEpisodeDetail) {
    guard lifecycle.isOnScreen else {
      Self.log.debug("startObservation: skipped off-screen")
      return
    }

    let started = lifecycle.startObservation { [weak self] in
      guard let self else { return }
      await withTaskGroup(of: ObservationCompletion.self) { group in
        group.addTask { [weak self] in
          guard let self else { return .episode }
          await observeEpisode(detail)
          return .episode
        }
        group.addTask { [weak self] in
          guard let self else { return .transcript }
          await observeTranscript(detail.id)
          return .transcript
        }
        group.addTask { [weak self] in
          guard let self else { return .transcriptionCheckpoint }
          await observeTranscriptionCheckpoint(detail.id)
          return .transcriptionCheckpoint
        }
        while let completion = await group.next() {
          switch completion {
          case .episode:
            group.cancelAll()
            return
          case .transcript, .transcriptionCheckpoint:
            continue
          }
        }
      }
    }

    if !started {
      Self.log.debug("Observation already active; not starting observation")
    }
  }

  private func observeEpisode(_ detail: PodcastEpisodeDetail) async {
    Self.log.debug("Starting observation for episode: \(detail.toString)")

    do {
      for try await updated in observatory.podcastEpisodeDetail(detail.id) {
        try Task.checkCancellation()
        guard lifecycle.isOnScreen else { return }

        Self.log.debug(
          "Updating observed episode: \(String(describing: updated?.detail.toString))"
        )

        guard let updated
        else {
          Self.log.debug("Episode was deleted")
          // Post-deletion strategy: synthesize an `UnsavedPodcastEpisode`
          // from the just-cached detail we were observing. This diverges
          // from `PodcastDetailViewModel`, which re-parses the feed via
          // `loadPresentationFromFeed()`: podcasts have a per-feed RSS
          // endpoint we can fall back to, but episodes don't — the cached
          // row is the only thing available locally. The trade-off is
          // instant fallback at the cost of potentially-stale fields until
          // the next observation cycle.
          let deletedAsUnsaved: UnsavedPodcastEpisode
          do {
            deletedAsUnsaved = try detail.toOriginalUnsavedPodcastEpisode()
          } catch {
            Self.log.caughtError(
              "observeEpisode: failed to convert deleted episode back to unsaved",
              error
            )
            return
          }
          tags = []
          // Wipe the stale saved score before transition() queues the
          // unsaved-side refetch.
          score = nil
          transition(to: .unsaved(deletedAsUnsaved))
          return
        }

        if tags != updated.tags {
          tags = updated.tags
        }

        guard updated.detail != state.savedDetail
        else {
          Self.log.debug("Observed episode unchanged; skipping transition")
          continue
        }

        transition(to: .saved(updated.detail))
      }
    } catch {
      Self.log.caughtError(
        "observeEpisode: observation failed for \(detail.toString)",
        error
      )
    }
  }

  private func observeTranscript(_ episodeID: Episode.ID) async {
    do {
      for try await transcript in observatory.transcript(episodeID) {
        try Task.checkCancellation()
        guard
          lifecycle.isOnScreen,
          state.savedDetail?.id == episodeID
        else {
          return
        }
        savedTranscript = .loaded(transcript)
      }
    } catch {
      if lifecycle.isOnScreen,
        state.savedDetail?.id == episodeID
      {
        savedTranscript = .pending
      }
      Self.log.caughtError(
        "observeTranscript: observation failed for \(episodeID)",
        error
      )
    }
  }

  private func observeTranscriptionCheckpoint(_ episodeID: Episode.ID) async {
    do {
      for try await checkpoint in observatory.transcriptionCheckpoint(episodeID) {
        try Task.checkCancellation()
        guard
          lifecycle.isOnScreen,
          state.savedDetail?.id == episodeID
        else {
          return
        }
        transcriptionCheckpointProgress = checkpoint?.progress
      }
    } catch {
      if lifecycle.isOnScreen,
        state.savedDetail?.id == episodeID
      {
        transcriptionCheckpointProgress = nil
      }
      Self.log.caughtError(
        "observeTranscriptionCheckpoint: observation failed for \(episodeID)",
        error
      )
    }
  }

  // MARK: - Recommendation Observation

  @ObservationIgnored
  private let unsavedEpisodeEmbeddingScorer = UnsavedEpisodeEmbeddingScorer()

  private struct RecommendationScoringSnapshot: Equatable, Sendable {
    let scoringRevision: Int
    let state: State

    enum State: Equatable, Sendable {
      case unsaved(
        mediaGUID: MediaGUID,
        embeddingRevision: Int,
        embeddingSource: String
      )
      case saved(mediaGUID: MediaGUID, episodeID: Episode.ID)
    }
  }

  @ObservationIgnored
  private lazy var recommendationCoordinator = RecommendationScoringCoordinator<
    RecommendationScoringSnapshot, EpisodeDetailDisplayedScore?
  >(
    makeSnapshot: { [weak self] in
      guard let self else { return nil }
      return currentRecommendationScoringSnapshot()
    },
    score: { [weak self] in
      guard let self, let source = currentRecommendationSource()
      else { return .cancelled }
      do {
        let (result, cacheable) = try await computeRecommendation(source: source)
        return cacheable ? .cacheable(result) : .uncacheable(result)
      } catch is CancellationError {
        return .cancelled
      } catch {
        Self.log.caughtError("recommendation scoring failed", error)
        return .uncacheable(nil)
      }
    },
    apply: { [weak self] in
      guard let self else { return }
      score = $0
    },
    refreshOnAssetsLoaded: true
  )

  private func currentRecommendationScoringSnapshot() -> RecommendationScoringSnapshot? {
    guard let snapshotState = currentSnapshotState() else { return nil }
    return RecommendationScoringSnapshot(
      scoringRevision: recommendationEngine.scoringRevision,
      state: snapshotState
    )
  }

  private func currentSnapshotState() -> RecommendationScoringSnapshot.State? {
    switch state {
    case .initial:
      return nil
    case .unsaved(let unsaved):
      return .unsaved(
        mediaGUID: unsaved.mediaGUID,
        embeddingRevision: contextualEmbedding.revision,
        embeddingSource: unsaved.searchableString
      )
    case .saved(let detail):
      return .saved(
        mediaGUID: detail.mediaGUID,
        episodeID: detail.id
      )
    }
  }

  private enum RecommendationSource {
    case unsaved(UnsavedPodcastEpisode)
    case saved(Episode.ID)
  }

  private func currentRecommendationSource() -> RecommendationSource? {
    switch state {
    case .initial: return nil
    case .unsaved(let unsavedPodcastEpisode): return .unsaved(unsavedPodcastEpisode)
    case .saved(let detail): return .saved(detail.id)
    }
  }

  private func startRecommendationObservation() {
    guard lifecycle.isOnScreen else {
      Self.log.debug("startRecommendationObservation: skipped off-screen")
      return
    }
    recommendationCoordinator.startObservations()
    recommendationCoordinator.refresh()
  }

  private func computeRecommendation(
    source: RecommendationSource
  ) async throws -> (EpisodeDetailDisplayedScore?, cacheable: Bool) {
    switch source {
    case .saved(let episodeID):
      return (try await scoreSavedEpisode(episodeID), true)
    case .unsaved(let unsavedPodcastEpisode):
      return try await scoreUnsavedEpisode(unsavedPodcastEpisode)
    }
  }

  private func scoreSavedEpisode(
    _ episodeID: Episode.ID
  ) async throws -> EpisodeDetailDisplayedScore {
    guard try await recommendationRepo.embedding(for: episodeID) != nil else {
      return .pending
    }
    // The embedding exists but the engine cache is still cold (too few
    // signals to build a scoring context): keep showing pending rather than
    // letting the section vanish.
    guard let score = try await recommendationEngine.recommendation(for: episodeID)
    else { return .pending }
    return .recommendation(score)
  }

  private func scoreUnsavedEpisode(
    _ unsavedPodcastEpisode: UnsavedPodcastEpisode
  ) async throws -> (EpisodeDetailDisplayedScore?, cacheable: Bool) {
    let (score, cacheable) = try await unsavedEpisodeEmbeddingScorer.similarityScore(
      for: unsavedPodcastEpisode
    )
    guard cacheable else { return (nil, false) }
    guard let score else { return (nil, true) }
    return (.similarity(score), true)
  }

  // MARK: - Private Helpers

  private func transition(to newState: EpisodeDetailState) {
    guard newState != state else { return }
    Self.log.debug("transitioning state \(state.toString) → \(newState.toString)")
    if newState.savedDetail?.id != state.savedDetail?.id {
      transcriptionCheckpointProgress = nil
      savedTranscript = .pending
    }
    state = newState
    guard lifecycle.isOnScreen else { return }
    recommendationCoordinator.refresh()
  }

  private func loadAndPlay(_ podcastEpisode: PodcastEpisode, seekTo seconds: Int) async throws {
    try await playManager.load(podcastEpisode)
    guard sharedState.onDeck?.id == podcastEpisode.id else { return }
    await playManager.seek(to: CMTime.seconds(Double(seconds)))
    await playManager.play()
  }

  // Saves an unsaved or listed episode first. A saved one is fetched in full,
  // since the detail holds it without its transcript.
  private func getOrCreatePodcastEpisode() async throws -> PodcastEpisode {
    let podcastEpisode: PodcastEpisode
    switch state {
    case .saved(let saved):
      guard let fetched = try await repo.podcastEpisode(saved.id) else {
        throw EpisodeNotFoundError(episodeID: saved.id)
      }
      return fetched
    case .unsaved(let unsavedPodcastEpisode):
      podcastEpisode = try await unsavedPodcastEpisode.getOrCreatePodcastEpisodeSavingSeries()
    case .initial(let listedEpisode):
      podcastEpisode = try await listedEpisode.getOrCreatePodcastEpisode()
    }
    let detail = PodcastEpisodeDetail(podcastEpisode)
    transition(to: .saved(detail))
    guard lifecycle.isOnScreen else { return podcastEpisode }
    startObservation(detail)
    startRecommendationObservation()
    return podcastEpisode
  }

  private func getOrCreateDetail() async throws -> PodcastEpisodeDetail {
    if let saved = state.savedDetail { return saved }
    return PodcastEpisodeDetail(try await getOrCreatePodcastEpisode())
  }
}
