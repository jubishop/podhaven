// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import Logging
import PodHavenData
import PodHavenKit
import SwiftUI
import Tagged

// MARK: - Types

struct RecommendationScore: Sendable {
  let value: Float
  let reasons: RecommendationReason

  // Stretches the [0.5, max] segment onto [0.5, 1.0] so the top observed
  // candidate displays as 100%, leaving sub-baseline scores untouched.
  fileprivate static func rescaledForDisplay(value: Float, max: Float) -> Float {
    guard value > 0.5, max > 0.5 else { return value }
    let stretched = (value - 0.5) * 0.5 / (max - 0.5)
    return Swift.min(1.0, 0.5 + stretched)
  }

  fileprivate func rescaledForDisplay(max: Float) -> RecommendationScore {
    RecommendationScore(
      value: Self.rescaledForDisplay(value: value, max: max),
      reasons: reasons
    )
  }
}

struct RecommendationReason: OptionSet, Hashable, Sendable {
  let rawValue: UInt8

  static let similarToLiked = Self(rawValue: 1 << 0)
  static let podcastAffinity = Self(rawValue: 1 << 1)
  static let recentlyPublished = Self(rawValue: 1 << 2)

  var orderedMembers: [Self] {
    Self.displayOrder.filter { contains($0) }
  }

  private static let displayOrder: [Self] = [
    .similarToLiked,
    .podcastAffinity,
    .recentlyPublished,
  ]
}

// MARK: - Container

extension Container {
  var recommendationEngine: Factory<RecommendationEngine> {
    Factory(self) { RecommendationEngine() }.scope(.cached)
  }
}

// MARK: - RecommendationEngine

struct RecommendationEngine: Sendable {
  @DynamicInjected(\.contextualEmbedding) private var contextualEmbedding
  @DynamicInjected(\.continuousClockNow) private var continuousClockNow
  @DynamicInjected(\.longLivedTasks) private var longLivedTasks
  @DynamicInjected(\.observatory) private var observatory
  @DynamicInjected(\.recommendationRepo) private var recommendationRepo
  @DynamicInjected(\.sleeper) private var sleeper
  @DynamicInjected(\.taskPriority) private var taskPriority

  private static let log = Log.as(LogSubsystem.Recommendations.engine)

  static let minimumDataThreshold = 3
  private static let minimumScoreThreshold: Float = 0.1

  private static let recommendationPoolSize = 100

  private static let lovedWeight: Float = 1.0
  private static let likedWeight: Float = 0.6
  private static let partialWeight: Float = 0.5
  private static let affinityPrior: Float = 2.0
  private static let dislikedAffinityWeight: Float = 0.4
  private static let decayHalfLifeDays: Double = 180

  // MARK: - Cached Scoring Context

  private let cache = ThreadSafe<ScoringContext?>(nil)
  // A trigger lets a running rebuild finish and then reruns it once, so an
  // embedding backfill's steady retriggers can't starve a slow rebuild.
  private let cacheDebounce = Debounce(
    duration: .seconds(5),
    priority: .utility,
    runningActionPolicy: .finishThenRerun
  )
  private let recommendationsDebounce = Debounce(
    duration: .seconds(5),
    priority: .utility,
    runningActionPolicy: .finishThenRerun
  )
  private let startOnce = Once()

  private let rescanGate = RescanGate()

  // Display-rescaling anchor; only `topRecommendations` (full pool) writes it
  // so per-call surfaces share the same denominator. 1.0 until first rebuild.
  private let observedMaxScore = ThreadSafe<Float>(1.0)

  // Recompute the whitening transform only when the corpus turns over enough
  // that the cached mean drifts past ~1% in display-rounded scores.
  private static let whiteningCountGrowthMax: Float = 1.25
  private static let whiteningCountShrinkMin: Float = 0.8

  // Invalidated by any of: model revision change, the current revision's
  // current-recipe embedding count moving outside [shrink, growth], or the
  // user enabling exploratory mode when the cached transform was computed
  // with fewer PCs.
  private let cachedWhiteningTransform = ThreadSafe<
    (
      transform: WhiteningTransform, revision: Int, count: Int,
      principalComponentCount: Int
    )?
  >(nil)

  // Bumps whenever scoring output can change — a context-cache rebuild or a
  // `podcastAffinityWeight` change. Subscribers watch `$scoringRevision.stream()`
  // to know when to re-score; the value itself is uninteresting.
  @Broadcasted var scoringRevision: Int = 0

  // True once a non-nil scoring context is cached, false when a rebuild yields
  // none. Observable so SwiftUI surfaces that persist a recommendation ordering
  // can hide the option while scoring would be meaningless.
  @Broadcasted var hasScoringContext: Bool = false

  fileprivate init() {}

  // MARK: - Public API

  // Idempotent. Public scoring methods do NOT auto-call `start()` — they
  // read whatever the cache currently has and return empty when it's nil.
  func start() {
    startOnce.run {
      startObservations()
    }
  }

  // `.inactive` is treated as a no-op so transient system events (Control
  // Center, banners) don't defer rescans; only true `.background` does.
  func handleScenePhaseChange(to scenePhase: ScenePhase) {
    switch scenePhase {
    case .active:
      Self.log.debug("activated")
      switch rescanGate.enterForeground() {
      case .none:
        break
      case .recommendations:
        Self.log.debug("Running deferred recommendations rebuild on foreground")
        scheduleTopRecommendationsRebuild()
      case .cache:
        Self.log.debug("Running deferred cache rebuild on foreground")
        scheduleCacheRebuild()
      }
    case .background:
      Self.log.debug("backgrounded")
      rescanGate.enterBackground()
      if cacheDebounce.cancel() {
        rescanGate.deferOrProceed(.cache)
      }
      if recommendationsDebounce.cancel() {
        rescanGate.deferOrProceed(.recommendations)
      }
    default:
      break
    }
  }

  func handleThermalPressureChange(to pressure: ThermalPressure) {
    guard !pressure.permitsDiscretionaryWork else {
      runDeferredRescan(rescanGate.updateThermalPressure(pressure))
      return
    }

    _ = rescanGate.updateThermalPressure(pressure)
    Self.log.info("Suspending recommendation rescans for thermal pressure=\(pressure.rawValue)")
    if cacheDebounce.cancel() { rescanGate.deferOrProceed(.cache) }
    if recommendationsDebounce.cancel() {
      rescanGate.deferOrProceed(.recommendations)
    }
  }

  private func runDeferredRescan(_ rescan: DeferredRescan) {
    switch rescan {
    case .none:
      break
    case .recommendations:
      Self.log.debug("Running deferred recommendations rebuild")
      scheduleTopRecommendationsRebuild()
    case .cache:
      Self.log.debug("Running deferred cache rebuild")
      scheduleCacheRebuild()
    }
  }

  // Unlike `topRecommendations`, there's no candidate filter, no minimum
  // floor, and no limit. Returns empty if `start()` hasn't yet hydrated
  // the cache. Candidates without an embedding from the current model
  // revision are omitted from the result map, so callers can use map
  // membership as an "is scorable" check.
  func recommendations(
    for episodes: [Episode]
  ) async throws -> [Episode.ID: RecommendationScore] {
    try await recommendations(
      for: episodes.map {
        CandidateEpisode(id: $0.id, podcastID: $0.podcastID, pubDate: $0.pubDate)
      }
    )
  }

  private func scoredCandidates(
    _ candidates: [CandidateEpisode]
  ) async throws -> [Episode.ID: RecommendationScore] {
    guard !candidates.isEmpty, let context = cache() else { return [:] }
    return try await scoreEpisodes(candidates, context: context)
  }

  func recommendations(
    for candidates: [CandidateEpisode]
  ) async throws -> [Episode.ID: RecommendationScore] {
    let scores = try await scoredCandidates(candidates)
    let displayMax = observedMaxScore()
    return scores.mapValues { $0.rescaledForDisplay(max: displayMax) }
  }

  // Raw scores preserve ordering above the display anchor. Membership comes
  // from the caller; episodes without current-revision embeddings are omitted.
  func unscaledRecommendationScores(
    for candidates: [CandidateEpisode]
  ) async throws -> [Episode.ID: Float] {
    try await scoredCandidates(candidates).mapValues(\.value)
  }

  // Resolve arbitrary saved episodes, including those already in the queue.
  func unscaledRecommendationScores(
    forEpisodeIDs episodeIDs: [Episode.ID]
  ) async throws -> [Episode.ID: Float] {
    try await unscaledRecommendationScores(
      for: recommendationRepo.candidateEpisodes(for: episodeIDs)
    )
  }

  // Returns nil if the episode doesn't exist, has no current-revision
  // embedding, or the cache is cold.
  func recommendation(for episodeID: Episode.ID) async throws -> RecommendationScore? {
    let candidates = try await recommendationRepo.candidateEpisodes(for: [episodeID])
    return try await recommendations(for: candidates)[episodeID]
  }

  // Scores each embedding against the cached centroid, positionally aligned
  // with the input. An element is nil while the cache is cold (callers hide
  // the section) or when its dimension doesn't match the centroid. `@concurrent`
  // so the vDSP whitening + dot-product loop runs on the cooperative pool off
  // the caller's actor; reads `cache()` / `observedMaxScore()` once.
  @concurrent func similarityScores(forEmbeddings embeddings: [[Float]]) async throws -> [Float?] {
    guard let context = cache() else {
      return [Float?](repeating: nil, count: embeddings.count)
    }

    let displayMax = observedMaxScore()
    let stripCount = Self.principalComponentStripCount(for: context.deconeMode)
    let dim = context.positiveCentroid.count
    var scratch = [Float](repeating: 0, count: dim)
    var results = [Float?](repeating: nil, count: embeddings.count)
    try scratch.withUnsafeMutableBufferPointer { scratchPtr in
      for (index, embedding) in embeddings.enumerated() {
        if index % 64 == 0 { try Task.checkCancellation() }
        guard embedding.count == dim else { continue }
        let raw = embedding.withUnsafeBufferPointer { vec -> Float in
          if let whiteningTransform = context.whiteningTransform {
            unsafe whiteningTransform.apply(vec, strippingTopK: stripCount, into: scratchPtr)
            let projected = UnsafeBufferPointer(scratchPtr)
            return unsafe Self.similarity(
              of: projected,
              positive: context.positiveCentroid,
              negative: context.negativeCentroid
            )
          }
          return unsafe Self.similarity(
            of: vec,
            positive: context.positiveCentroid,
            negative: context.negativeCentroid
          )
        }
        // Same [-2, 2] → [0, 1] remap + display rescale the per-candidate
        // scorer uses, so this surface and recommendation(for:) read on the
        // same scale.
        let similarityValue = (raw + 2.0) / 4.0
        results[index] = RecommendationScore.rescaledForDisplay(
          value: similarityValue,
          max: displayMax
        )
      }
    }
    return results
  }

  @concurrent func topRecommendations(limit: Int) async throws -> [Episode.ID] {
    Self.log.debug("Generating top recommendations (limit: \(limit))")
    let totalStart = continuousClockNow()

    let candidatesStart = continuousClockNow()
    let candidates = try await recommendationRepo.allCandidateEpisodes()
    let candidatesDuration = continuousClockNow() - candidatesStart
    Self.log.debug(
      "perf: allCandidateEpisodes took \(candidatesDuration) for \(candidates.count) candidates"
    )

    guard !candidates.isEmpty, let context = cache() else {
      Self.log.debug(
        """
        perf: topRecommendations returned 0 \
        (\(candidates.isEmpty ? "no candidates" : "cache cold")) \
        in \(continuousClockNow() - totalStart)
        """
      )
      return []
    }

    let scoresStart = continuousClockNow()
    let scores = try await scoreEpisodes(candidates, context: context)
    let scoresDuration = continuousClockNow() - scoresStart
    Self.log.debug(
      """
      perf: scoreEpisodes took \(scoresDuration) \
      for \(candidates.count) candidates (\(scores.count) scored)
      """
    )
    guard !scores.isEmpty else {
      Self.log.debug(
        "perf: topRecommendations returned 0 (no scores) in \(continuousClockNow() - totalStart)"
      )
      return []
    }

    // Anchor display rescaling to the full-pool max (before threshold filter)
    // so the same episode reads consistently across upNext and detail views.
    let batchMax = scores.values.map(\.value).max() ?? 1.0

    var top: [Episode.ID] = []
    if limit > 0 {
      try Task.checkCancellation()

      struct ScoredCandidate {
        let id: Episode.ID
        let pubDate: Date
        let score: RecommendationScore
      }
      let rankStart = continuousClockNow()
      var ranked = [ScoredCandidate](capacity: candidates.count)
      for candidate in candidates {
        guard let score = scores[candidate.id],
          score.value >= Self.minimumScoreThreshold
        else { continue }
        ranked.append(
          ScoredCandidate(id: candidate.id, pubDate: candidate.pubDate, score: score)
        )
      }
      ranked.sort { a, b in
        if a.score.value != b.score.value { return a.score.value > b.score.value }
        if a.pubDate != b.pubDate { return a.pubDate > b.pubDate }
        return a.id > b.id
      }
      let rankDuration = continuousClockNow() - rankStart
      Self.log.debug(
        """
        perf: rank+sort took \(rankDuration) \
        (\(ranked.count) above threshold of \(scores.count) scored)
        """
      )

      top = ranked.prefix(limit).map(\.id)
    }

    // Defer the display-anchor write until past the final cancellation point
    // so a cancelled pass cannot publish a stale anchor.
    try Task.checkCancellation()
    observedMaxScore(batchMax)

    let totalDuration = continuousClockNow() - totalStart
    Self.log.debug(
      """
      perf: topRecommendations(limit: \(limit)) total \(totalDuration) — \
      \(top.count) returned from \(candidates.count) candidates
      """
    )
    return top
  }

  // MARK: - ScoringContext

  // Frozen snapshot reused until the next rebuild. `deconeMode` is captured
  // here because changing it reshapes the centroids and invalidates the cache.
  private struct ScoringContext: Sendable {
    let embeddingRevision: Int
    let positiveCentroid: [Float]
    let negativeCentroid: [Float]?
    let podcastAffinities: [Podcast.ID: Float]
    let freshnessCadences: [Podcast.ID: FreshnessCadence]
    let whiteningTransform: WhiteningTransform?
    let deconeMode: UserSettings.RecommendationDeconeMode
  }

  private static func principalComponentStripCount(
    for mode: UserSettings.RecommendationDeconeMode
  ) -> Int {
    switch mode {
    case .focused: 0
    case .exploratory: WhiteningTransform.principalComponentCount
    }
  }

  // Triggers funnel through `cacheDebounce` so bulk inserts and rapid episode
  // changes collapse into a single rebuild. The action re-fetches inputs at
  // fire time so a write between trigger and fire isn't missed.
  private func startObservations() {
    longLivedTasks.run(priority: taskPriority(.utility)) {
      let pipelineVersion = EmbeddingPipelineVersion(
        embeddingRevision: contextualEmbedding.revision
      )
      var retryDelay: Duration = .seconds(1)
      while !Task.isCancelled {
        do {
          for try await _ in observatory.scoringContextInputsWithoutPartialSignals(
            pipelineVersion: pipelineVersion
          ) {
            guard !Task.isCancelled else { return }
            retryDelay = .seconds(1)
            scheduleCacheRebuild()
          }
        } catch {
          Self.log.caughtError("scoringContextInputs observation failed", error)
          try? await sleeper.sleep(for: retryDelay)
          retryDelay = min(retryDelay * 2, .seconds(60))
        }
      }
    }

    // Partial-listen bitmaps and lastPlayedDate are excluded from the GRDB
    // observation's tracked region, so switching episode is how the engine
    // learns about completed listens.
    longLivedTasks.run(priority: taskPriority(.utility)) {
      let sharedState = Container.shared.sharedState()
      for await _ in sharedState.$currentEpisodeID.stream().dropFirst() {
        guard !Task.isCancelled else { return }
        scheduleCacheRebuild()
      }
    }

    // Mode reshapes the centroids, so we need a full cache rebuild.
    longLivedTasks.run(priority: taskPriority(.utility)) {
      let userSettings = Container.shared.userSettings()
      for await _ in userSettings.$recommendationDeconeMode.stream().dropFirst() {
        guard !Task.isCancelled else { return }
        scheduleCacheRebuild()
      }
    }

    // Weight is applied live in `scoreEpisodes`, not baked into the cached
    // context, so it needs no rebuild — but every scoring surface still has to
    // re-score: bump `scoringRevision` for the per-list scorers and rebuild the
    // Up Next set.
    longLivedTasks.run(priority: taskPriority(.utility)) {
      let userSettings = Container.shared.userSettings()
      for await _ in userSettings.$podcastAffinityWeight.stream().dropFirst() {
        guard !Task.isCancelled else { return }
        $scoringRevision.update { $0 += 1 }
        scheduleTopRecommendationsRebuild()
      }
    }
  }

  private func scheduleCacheRebuild() {
    guard rescanGate.deferOrProceed(.cache) == .proceed else {
      Self.log.debug("Cache rebuild deferred while discretionary work is unavailable")
      return
    }
    cacheDebounce {
      // Re-check at fire time because availability can change mid-debounce.
      guard rescanGate.deferOrProceed(.cache) == .proceed else {
        Self.log.debug("Cache rebuild deferred at fire because work is unavailable")
        return
      }
      do {
        let inputsStart = continuousClockNow()
        let embeddingRevision = contextualEmbedding.revision
        let inputs = try await recommendationRepo.allScoringContextInputs(
          pipelineVersion: EmbeddingPipelineVersion(embeddingRevision: embeddingRevision)
        )
        let deconeMode = Container.shared.userSettings().recommendationDeconeMode
        let whiteningTransform = try await currentWhiteningTransform(
          for: inputs,
          currentRevision: embeddingRevision,
          principalComponentCount: Self.principalComponentStripCount(for: deconeMode)
        )
        let inputsDuration = continuousClockNow() - inputsStart
        Self.log.debug(
          """
          perf: allScoringContextInputs took \(inputsDuration) — \
          rated=\(inputs.ratedSignals.count) partial=\(inputs.partialSignals.count) \
          embeddings=\(inputs.signalEmbeddings.count) cadences=\(inputs.freshnessCadences.count) \
          whiteningTransform=\(whiteningTransform == nil ? "nil" : "ready") \
          deconeMode=\(deconeMode.rawValue)
          """
        )

        let buildStart = continuousClockNow()
        let context = Self.buildContext(
          from: inputs,
          embeddingRevision: embeddingRevision,
          whiteningTransform: whiteningTransform,
          deconeMode: deconeMode
        )
        let buildDuration = continuousClockNow() - buildStart
        Self.log.debug(
          "perf: buildContext took \(buildDuration) — context=\(context == nil ? "nil" : "ready")"
        )

        try Task.checkCancellation()
        cache(context)
        $hasScoringContext.new(context != nil)
        $scoringRevision.update { $0 += 1 }
        scheduleTopRecommendationsRebuild()
      } catch {
        Self.log.caughtError("scoring context rebuild failed", error)
      }
    }
  }

  private func scheduleTopRecommendationsRebuild() {
    guard rescanGate.deferOrProceed(.recommendations) == .proceed else {
      Self.log.debug("Recommendations rebuild deferred while discretionary work is unavailable")
      return
    }
    recommendationsDebounce {
      // Re-check at fire time because availability can change mid-debounce.
      guard rescanGate.deferOrProceed(.recommendations) == .proceed else {
        Self.log.debug("Recommendations rebuild deferred at fire because work is unavailable")
        return
      }
      let sharedState = Container.shared.sharedState()
      do {
        let pool = try await topRecommendations(limit: Self.recommendationPoolSize)
        try Task.checkCancellation()
        sharedState.setRecommendedEpisodePool(pool)
      } catch {
        Self.log.caughtError("recommendation pool rebuild failed", error)
      }
    }
  }

  // MARK: - Build Context

  private static func buildContext(
    from inputs: ScoringContextInputs,
    embeddingRevision: Int,
    whiteningTransform: WhiteningTransform?,
    deconeMode: UserSettings.RecommendationDeconeMode
  ) -> ScoringContext? {
    let totalSignalCount = inputs.ratedSignals.count + inputs.partialSignals.count
    guard totalSignalCount >= minimumDataThreshold else {
      log.debug(
        """
        Not enough signal data (\(totalSignalCount)/\(minimumDataThreshold)), \
        cached context cleared
        """
      )
      return nil
    }

    guard inputs.hasAnyEmbeddings else {
      log.debug("No embeddings computed yet, cached context cleared")
      return nil
    }

    let (positive, negative) = buildCentroids(
      ratedSignals: inputs.ratedSignals,
      partialSignals: inputs.partialSignals,
      embeddings: inputs.signalEmbeddings,
      whiteningTransform: whiteningTransform,
      deconeMode: deconeMode
    )
    guard let positiveCentroid = positive else {
      log.debug("No positive centroid (no signal embeddings available), cached context cleared")
      return nil
    }

    return ScoringContext(
      embeddingRevision: embeddingRevision,
      positiveCentroid: positiveCentroid,
      negativeCentroid: negative,
      podcastAffinities: computePodcastAffinities(
        ratedSignals: inputs.ratedSignals,
        partialSignals: inputs.partialSignals
      ),
      freshnessCadences: inputs.freshnessCadences,
      whiteningTransform: whiteningTransform,
      deconeMode: deconeMode
    )
  }

  // MARK: - Score Episodes

  @concurrent private func scoreEpisodes(
    _ candidates: [CandidateEpisode],
    context: ScoringContext
  ) async throws -> [Episode.ID: RecommendationScore] {
    let episodeIDs = candidates.map(\.id)

    let embeddingsStart = continuousClockNow()
    let embeddings = try await recommendationRepo.embeddings(for: episodeIDs)
    let embeddingsDuration = continuousClockNow() - embeddingsStart
    Self.log.debug(
      """
      perf: embeddings(for:) took \(embeddingsDuration) \
      for \(episodeIDs.count) ids (\(embeddings.count) returned)
      """
    )

    let mathStart = continuousClockNow()
    try Task.checkCancellation()
    let now = Date()
    let affinityWeight = Float(Container.shared.userSettings().podcastAffinityWeight)
    let similarityWeight = max(0, 1.0 - affinityWeight)
    let stripCount = Self.principalComponentStripCount(for: context.deconeMode)
    let dim = context.positiveCentroid.count
    var scratch = [Float](repeating: 0, count: dim)
    var scores = [Episode.ID: RecommendationScore](capacity: candidates.count)
    try scratch.withUnsafeMutableBufferPointer { scratchPtr in
      for (index, candidate) in candidates.enumerated() {
        if index % 64 == 0 { try Task.checkCancellation() }
        guard let embedding = embeddings[id: candidate.id],
          embedding.embeddingRevision == context.embeddingRevision
        else { continue }
        scores[candidate.id] = unsafe scoreCandidate(
          embedding: embedding,
          podcastID: candidate.podcastID,
          pubDate: candidate.pubDate,
          positiveCentroid: context.positiveCentroid,
          negativeCentroid: context.negativeCentroid,
          podcastAffinities: context.podcastAffinities,
          freshnessCadence: context.freshnessCadences[candidate.podcastID]
            ?? FreshnessCadence.default,
          whiteningTransform: context.whiteningTransform,
          stripCount: stripCount,
          similarityWeight: similarityWeight,
          affinityWeight: affinityWeight,
          scratch: scratchPtr,
          now: now
        )
      }
    }
    let mathDuration = continuousClockNow() - mathStart
    Self.log.debug(
      "perf: scoring math took \(mathDuration) for \(candidates.count) candidates"
    )
    return scores
  }

  // MARK: - Build Centroids

  private static func buildCentroids(
    ratedSignals: [SignalEpisode],
    partialSignals: [PartialSignal],
    embeddings: IdentifiedArray<Episode.ID, EpisodeEmbedding>,
    whiteningTransform: WhiteningTransform?,
    deconeMode: UserSettings.RecommendationDeconeMode
  ) -> (positive: [Float]?, negative: [Float]?) {
    let now = Date()
    let stripCount = principalComponentStripCount(for: deconeMode)

    // Size the accumulators from the first available embedding; signals
    // without embeddings, or with another dimension, are skipped below.
    let dim: Int? = {
      for signal in ratedSignals {
        if let cached = embeddings[id: signal.id] { return cached.dimension }
      }
      for partial in partialSignals {
        if let cached = embeddings[id: partial.id] { return cached.dimension }
      }
      return nil
    }()
    guard let dim else { return (nil, nil) }

    var positiveSum = [Float](repeating: 0, count: dim)
    var negativeSum = [Float](repeating: 0, count: dim)
    var positiveWeight: Float = 0
    var negativeWeight: Float = 0
    var scratch = [Float](repeating: 0, count: dim)

    positiveSum.withUnsafeMutableBufferPointer { positivePtr in
      negativeSum.withUnsafeMutableBufferPointer { negativePtr in
        scratch.withUnsafeMutableBufferPointer { scratchPtr in
          func accumulate(
            embedding: EpisodeEmbedding,
            weight: Float,
            into target: UnsafeMutableBufferPointer<Float>
          ) {
            unsafe embedding.withFloatBuffer { vec in
              guard vec.count == target.count else { return }
              if let whiteningTransform {
                unsafe whiteningTransform.apply(
                  vec,
                  strippingTopK: stripCount,
                  into: scratchPtr
                )
                let projected = UnsafeBufferPointer(scratchPtr)
                unsafe VectorMath.scaledAddInPlace(
                  projected,
                  scalar: weight,
                  into: target
                )
              } else {
                unsafe VectorMath.scaledAddInPlace(
                  vec,
                  scalar: weight,
                  into: target
                )
              }
            }
          }

          for signal in ratedSignals {
            guard let cached = embeddings[id: signal.id] else { continue }
            let decay = temporalDecay(from: signal.ratingDate, now: now)
            switch signal.rating {
            case .loved:
              let w = lovedWeight * decay
              unsafe accumulate(embedding: cached, weight: w, into: positivePtr)
              positiveWeight += w
            case .liked:
              let w = likedWeight * decay
              unsafe accumulate(embedding: cached, weight: w, into: positivePtr)
              positiveWeight += w
            case .disliked:
              unsafe accumulate(embedding: cached, weight: decay, into: negativePtr)
              negativeWeight += decay
            case .notInterested:
              Assert.fatal(
                """
                buildCentroids received notInterested signal — \
                Episode.hasRatingSignal filter regressed
                """
              )
            }
          }

          for partial in partialSignals {
            guard let cached = embeddings[id: partial.id] else { continue }
            let weight =
              partialWeight * Float(partial.coverageRatio)
              * temporalDecay(from: partial.lastPlayedDate, now: now)
            unsafe accumulate(embedding: cached, weight: weight, into: positivePtr)
            positiveWeight += weight
          }
        }
      }
    }

    let positive = positiveWeight > 0 ? VectorMath.normalize(positiveSum) : nil
    let negative = negativeWeight > 0 ? VectorMath.normalize(negativeSum) : nil
    return (positive, negative)
  }

  // MARK: - Score Candidate

  // Pulled out so the same dot-product path runs for whitened and raw inputs
  // without a cross-branch `UnsafeBufferPointer<Float>` assignment.
  private static func similarity(
    of vector: UnsafeBufferPointer<Float>,
    positive: [Float],
    negative: [Float]?
  ) -> Float {
    guard vector.count == positive.count else { return 0 }
    var similarity = positive.withUnsafeBufferPointer { posPtr in
      unsafe VectorMath.dotProduct(vector, posPtr)
    }
    if let negative {
      similarity -= negative.withUnsafeBufferPointer { negPtr in
        unsafe VectorMath.dotProduct(vector, negPtr)
      }
    }
    return similarity
  }

  private func scoreCandidate(
    embedding: EpisodeEmbedding,
    podcastID: Podcast.ID,
    pubDate: Date,
    positiveCentroid: [Float],
    negativeCentroid: [Float]?,
    podcastAffinities: [Podcast.ID: Float],
    freshnessCadence: FreshnessCadence,
    whiteningTransform: WhiteningTransform?,
    stripCount: Int,
    similarityWeight: Float,
    affinityWeight: Float,
    scratch: UnsafeMutableBufferPointer<Float>,
    now: Date
  ) -> RecommendationScore {
    let raw = unsafe embedding.withFloatBuffer { vec -> Float in
      if let whiteningTransform {
        unsafe whiteningTransform.apply(vec, strippingTopK: stripCount, into: scratch)
        let projected = UnsafeBufferPointer(scratch)
        return unsafe Self.similarity(
          of: projected,
          positive: positiveCentroid,
          negative: negativeCentroid
        )
      }
      return unsafe Self.similarity(
        of: vec,
        positive: positiveCentroid,
        negative: negativeCentroid
      )
    }
    // Remap from [-2, 2] to [0, 1]
    let similarityValue = (raw + 2.0) / 4.0

    let affinity = podcastAffinities[podcastID] ?? 0
    // Remap from [-1, 1] to [0, 1]
    let remappedAffinity = (affinity + 1.0) / 2.0

    let features: [(weight: Float, value: Float, reason: RecommendationReason)] = [
      (similarityWeight, similarityValue, .similarToLiked),
      (affinityWeight, remappedAffinity, .podcastAffinity),
    ]
    let baseScore = features.reduce(Float(0)) { sum, feature in
      sum + feature.weight * feature.value
    }

    // Multiplicative gate: a year-old daily-news episode drops to ≈0
    // instead of being capped at the summand's weight.
    let freshness = FreshnessSignal.compute(
      pubDate: pubDate,
      cadence: freshnessCadence,
      now: now
    )
    let score = baseScore * freshness.multiplier

    var reasons = RecommendationReason()
    for feature in features where feature.value > 0.5 {
      reasons.insert(feature.reason)
    }
    if freshness.inPlateau {
      reasons.insert(.recentlyPublished)
    }

    return RecommendationScore(value: score, reasons: reasons)
  }

  // MARK: - Podcast Affinity

  private static func computePodcastAffinities(
    ratedSignals: [SignalEpisode],
    partialSignals: [PartialSignal]
  ) -> [Podcast.ID: Float] {
    let capacity = ratedSignals.count + partialSignals.count
    var podcastStats = [Podcast.ID: (positive: Float, negative: Float, total: Float)](
      capacity: capacity
    )

    for signal in ratedSignals {
      var stats = podcastStats[signal.podcastID] ?? (positive: 0, negative: 0, total: 0)
      stats.total += 1

      switch signal.rating {
      case .loved, .liked:
        stats.positive += 1
      case .disliked:
        stats.negative += dislikedAffinityWeight
      case .notInterested:
        Assert.fatal(
          """
          computePodcastAffinities received notInterested signal — \
          Episode.hasRatingSignal filter regressed
          """
        )
      }

      podcastStats[signal.podcastID] = stats
    }

    for partial in partialSignals {
      var stats = podcastStats[partial.podcastID] ?? (positive: 0, negative: 0, total: 0)
      stats.total += 1
      stats.positive += Float(partial.coverageRatio)
      podcastStats[partial.podcastID] = stats
    }

    // Bayesian smoothed affinity: (positive - negative) / (total + prior).
    return podcastStats.mapValues { stats in
      (stats.positive - stats.negative) / (stats.total + affinityPrior)
    }
  }

  // MARK: - Temporal Decay

  private static func temporalDecay(from date: Date?, now: Date) -> Float {
    guard let date else { return 1.0 }
    let daysSince = now.timeIntervalSince(date) / 86400
    guard daysSince > 0 else { return 1.0 }
    return Float(pow(0.5, daysSince / decayHalfLifeDays))
  }

  // MARK: - Whitening

  // Hot path: cached transform read. Cold path: one streaming corpus scan
  // plus power iteration. See `cachedWhiteningTransform` for invalidation.
  // The scan covers every `currentRevision` row, older recipes' included, but
  // the cache keys on the current-recipe count, so the transform is recomputed
  // as re-embedding after a revision change or recipe bump grows that count.
  private func currentWhiteningTransform(
    for inputs: ScoringContextInputs,
    currentRevision: Int,
    principalComponentCount: Int
  ) async throws -> WhiteningTransform? {
    guard inputs.hasAnyEmbeddings else { return nil }
    let count = inputs.currentRecipeEmbeddingCount
    if let cached = cachedWhiteningTransform(),
      cached.revision == currentRevision,
      cached.principalComponentCount >= principalComponentCount
    {
      if count == cached.count { return cached.transform }
      if cached.count > 0 {
        let ratio = Float(count) / Float(cached.count)
        if ratio >= Self.whiteningCountShrinkMin, ratio <= Self.whiteningCountGrowthMax {
          return cached.transform
        }
      }
    }

    let computeStart = continuousClockNow()
    guard
      let fresh = try await recommendationRepo.whiteningTransform(
        embeddingRevision: currentRevision,
        principalComponentCount: principalComponentCount
      )
    else { return nil }
    Self.log.debug(
      """
      perf: whiteningTransform recomputed in \(continuousClockNow() - computeStart) \
      (currentRecipeCount=\(count), revision=\(currentRevision), \
      recipeVersion=\(EmbeddingService.recipeVersion), pcs=\(fresh.principalComponents.count))
      """
    )
    cachedWhiteningTransform(
      (
        transform: fresh,
        revision: currentRevision,
        count: count,
        principalComponentCount: principalComponentCount
      )
    )
    return fresh
  }

}
