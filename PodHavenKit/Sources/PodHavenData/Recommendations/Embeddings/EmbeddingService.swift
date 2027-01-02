// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import IdentifiedCollections
import Logging
import PodHavenKit
import Tagged

// MARK: - EmbeddingService

package struct EmbeddingBatchResult: Equatable, Sendable {
  package let failedEpisodeCount: Int
}

public enum EmbeddingService {
  private static let log = Log.as(LogSubsystem.Recommendations.embedding)

  private struct CleanedEmbeddingText: Sendable {
    let title: String
    let description: String
  }

  private struct PreparedPodcastText: Sendable {
    let sourceTitle: String
    let sourceDescription: String
    let cleaned: CleanedEmbeddingText
  }

  private struct BatchMetrics: Sendable {
    var episodeCount = 0
    var podcastIDs: Set<Podcast.ID> = []
    var cleanInputCount = 0
    var inputByteCount = 0
    var maximumInputByteCount = 0
    var cleaningDuration: Duration = .zero
    var hashingDuration: Duration = .zero
    var embeddingDuration: Duration = .zero
    var databaseDuration: Duration = .zero

    mutating func recordCleanInput(_ text: String) {
      let byteCount = text.utf8.count
      cleanInputCount += 1
      inputByteCount += byteCount
      maximumInputByteCount = max(maximumInputByteCount, byteCount)
    }
  }

  private struct BatchState: Sendable {
    var metrics = BatchMetrics()
    var preparedPodcasts: [Podcast.ID: PreparedPodcastText] = [:]
    var podcastVectors: [Podcast.ID: [Float]?] = [:]
  }

  private struct ChunkResult: Sendable {
    let failedEpisodeCount: Int
    let state: BatchState
    let outcome: ChunkOutcome
  }

  private enum ChunkOutcome: Sendable {
    case completed
    case failed(any Error)
  }

  private enum BatchOutcome: String, Sendable {
    case completed
    case cancelled
    case failed

    var event: String {
      switch self {
      case .completed:
        "batchCompleted"
      case .cancelled:
        "batchCancelled"
      case .failed:
        "batchFailed"
      }
    }
  }

  private struct PendingEmbeddingWrites: Sendable {
    let podcastEmbeddings: [UnsavedPodcastEmbedding]
    let episodeEmbeddings: [UnsavedEpisodeEmbedding]
    let verifiedOnlyEpisodeIDs: [Episode.ID]
    let verificationDate: Date
    let failedEpisodeIDs: [Episode.ID]
    let succeededEpisodeIDs: [Episode.ID]
    let pipelineVersion: EmbeddingPipelineVersion
  }

  // Bump when any recipe knob below changes. Folded into source hashes so
  // cached vectors invalidate on tuning, and recorded on each episode
  // embedding so the whitening cache can count the rows re-embedded under it,
  // since recipe bumps rewrite every vector in place without changing the row
  // count or model revision.
  package static let recipeVersion = 2

  // Title weighs more than description to avoid boilerplate dominance.
  private static let titleWeight: Float = 0.6
  private static let descriptionWeight: Float = 0.4
  private static let podcastTitleWeight: Float = 0.6
  private static let podcastDescriptionWeight: Float = 0.4

  // Podcast vector blend ratio. Tuned low to preserve within-show
  // discrimination while still providing cross-show signal.
  private static let episodeBlendWeight: Float = 0.75
  private static let podcastBlendWeight: Float = 0.25

  // Regex<Substring> isn't Sendable upstream, but the compiled NFA is
  // immutable and matching is thread-safe. Precompile to avoid the
  // 2-per-episode recompile during the BG embedding pass.
  private nonisolated(unsafe) static let urlRegex = /https?:\/\/\S+/
  private nonisolated(unsafe) static let whitespaceRunRegex = /\s+/

  package static let cleanTextByteLimit = 64 * 1024

  // Chunking lets BG-task expiry preserve work already done instead of paying
  // for the whole library's hydration pass up front.
  private static let hydrationChunkSize = 64

  // MARK: - Upsert Episode Embeddings

  @discardableResult package static func upsertEpisodeEmbeddings(
    forIDs episodeIDs: [Episode.ID],
    embedding: ContextualEmbedding,
    pacer: BackgroundEmbeddingPacer? = nil
  ) async throws -> EmbeddingBatchResult {
    guard !episodeIDs.isEmpty else { return EmbeddingBatchResult(failedEpisodeCount: 0) }
    let recommendationRepo = Container.shared.recommendationRepo()
    let clockNow = Container.shared.continuousClockNow()
    let startedAt = clockNow()
    var failedEpisodeCount = 0
    var state = BatchState()

    do {
      for start in stride(from: 0, to: episodeIDs.count, by: hydrationChunkSize) {
        try Task.checkCancellation()
        let end = min(start + hydrationChunkSize, episodeIDs.count)
        let chunk = Array(episodeIDs[start..<end])
        let verificationDate = Date()
        let episodes: [EmbeddingSourceEpisode]
        do {
          let databaseStartedAt = clockNow()
          defer {
            state.metrics.databaseDuration += clockNow() - databaseStartedAt
          }
          episodes = try await recommendationRepo.episodes(for: chunk)
        }
        let result = await upsertEpisodeEmbeddings(
          for: episodes,
          embedding: embedding,
          verificationDate: verificationDate,
          state: state,
          clockNow: clockNow,
          pacer: pacer
        )
        state = result.state
        failedEpisodeCount += result.failedEpisodeCount
        switch result.outcome {
        case .completed:
          break
        case .failed(let error):
          throw error
        }
      }
    } catch let error as CancellationError {
      logBatchTelemetry(
        outcome: .cancelled,
        state: state,
        failedEpisodeCount: failedEpisodeCount,
        wallDuration: clockNow() - startedAt
      )
      throw error
    } catch {
      Self.log.caughtError(
        batchTelemetryMessage(
          outcome: .failed,
          state: state,
          failedEpisodeCount: failedEpisodeCount,
          wallDuration: clockNow() - startedAt
        ),
        error
      )
      throw error
    }

    logBatchTelemetry(
      outcome: .completed,
      state: state,
      failedEpisodeCount: failedEpisodeCount,
      wallDuration: clockNow() - startedAt
    )
    return EmbeddingBatchResult(failedEpisodeCount: failedEpisodeCount)
  }

  @discardableResult package static func upsertEpisodeEmbeddings(
    for episodes: [Episode],
    embedding: ContextualEmbedding
  ) async throws -> EmbeddingBatchResult {
    guard !episodes.isEmpty else { return EmbeddingBatchResult(failedEpisodeCount: 0) }
    let clockNow = Container.shared.continuousClockNow()
    let startedAt = clockNow()
    var state = BatchState()
    var failedEpisodeCount = 0

    do {
      let result = await upsertEpisodeEmbeddings(
        for: episodes.map(EmbeddingSourceEpisode.init),
        embedding: embedding,
        verificationDate: Date(),
        state: state,
        clockNow: clockNow,
        pacer: nil
      )
      state = result.state
      failedEpisodeCount = result.failedEpisodeCount
      let wallDuration = clockNow() - startedAt
      switch result.outcome {
      case .completed:
        break
      case .failed(let error):
        throw error
      }
      logBatchTelemetry(
        outcome: .completed,
        state: state,
        failedEpisodeCount: failedEpisodeCount,
        wallDuration: wallDuration
      )
      return EmbeddingBatchResult(failedEpisodeCount: failedEpisodeCount)
    } catch let error as CancellationError {
      logBatchTelemetry(
        outcome: .cancelled,
        state: state,
        failedEpisodeCount: failedEpisodeCount,
        wallDuration: clockNow() - startedAt
      )
      throw error
    } catch {
      Self.log.caughtError(
        batchTelemetryMessage(
          outcome: .failed,
          state: state,
          failedEpisodeCount: failedEpisodeCount,
          wallDuration: clockNow() - startedAt
        ),
        error
      )
      throw error
    }
  }

  private static func upsertEpisodeEmbeddings(
    for episodes: [EmbeddingSourceEpisode],
    embedding: ContextualEmbedding,
    verificationDate: Date,
    state initialState: BatchState,
    clockNow: @Sendable () -> ContinuousClock.Instant,
    pacer: BackgroundEmbeddingPacer?
  ) async -> ChunkResult {
    guard !episodes.isEmpty else {
      return ChunkResult(
        failedEpisodeCount: 0,
        state: initialState,
        outcome: .completed
      )
    }

    let queueSpeedDiagnostics = Container.shared.queueSpeedDiagnostics()
    let recommendationRepo = Container.shared.recommendationRepo()
    var state = initialState
    state.metrics.episodeCount += episodes.count
    state.metrics.podcastIDs.formUnion(episodes.map(\.podcastID))

    let episodeIDs = episodes.map(\.id)
    let podcastIDs = Array(Set(episodes.map(\.podcastID)))
    let embeddingsByEpisodeID: IdentifiedArray<Episode.ID, EpisodeEmbedding>
    let podcastsByID: IdentifiedArrayOf<Podcast>
    let podcastEmbeddings: IdentifiedArray<Podcast.ID, PodcastEmbedding>
    do {
      let databaseStartedAt = clockNow()
      defer {
        state.metrics.databaseDuration += clockNow() - databaseStartedAt
      }
      embeddingsByEpisodeID = try await recommendationRepo.embeddings(for: episodeIDs)
      podcastsByID = try await recommendationRepo.podcasts(for: podcastIDs)
      podcastEmbeddings = try await recommendationRepo.podcastEmbeddings(for: podcastIDs)
    } catch {
      return ChunkResult(
        failedEpisodeCount: 0,
        state: state,
        outcome: .failed(error)
      )
    }

    // One fsync per batch instead of one per episode.
    var pendingEpisodeEmbeddings = [UnsavedEpisodeEmbedding](capacity: episodes.count)
    var pendingPodcastEmbeddings = [UnsavedPodcastEmbedding](capacity: podcastIDs.count)

    // Embeddings whose source hash + revision still match but whose
    // contentUpdatedAt (episode or podcast) advanced past verificationDate.
    // Touching the date stops episodesNeedingEmbeddings from re-yielding them
    // without paying for a no-op vector recompute.
    var verifiedOnlyEpisodeIDs = [Episode.ID](capacity: episodes.count)

    var caughtCancellation: CancellationError?
    var failedEpisodeCount = 0
    var failedEpisodeIDs: [Episode.ID] = []
    var succeededEpisodeIDs: [Episode.ID] = []
    for episode in episodes {
      do {
        try Task.checkCancellation()
      } catch let error as CancellationError {
        caughtCancellation = error
        break
      } catch {
        return ChunkResult(
          failedEpisodeCount: failedEpisodeCount,
          state: state,
          outcome: .failed(error)
        )
      }

      let existingEmbedding = embeddingsByEpisodeID[id: episode.id]
      let podcast = podcastsByID[id: episode.podcastID]
      let cleaningStartedAt = clockNow()
      let cleanedEpisode = CleanedEmbeddingText(
        title: cleanText(episode.title),
        description: cleanText(episode.description ?? "")
      )
      state.metrics.recordCleanInput(episode.title)
      state.metrics.recordCleanInput(episode.description ?? "")

      let cleanedPodcast: CleanedEmbeddingText?
      if let podcast,
        let cached = state.preparedPodcasts[episode.podcastID],
        cached.sourceTitle == podcast.title,
        cached.sourceDescription == podcast.description
      {
        state.preparedPodcasts[episode.podcastID] = PreparedPodcastText(
          sourceTitle: podcast.title,
          sourceDescription: podcast.description,
          cleaned: cached.cleaned
        )
        cleanedPodcast = cached.cleaned
      } else if let podcast {
        let cleaned = CleanedEmbeddingText(
          title: cleanText(podcast.title),
          description: cleanText(podcast.description)
        )
        state.metrics.recordCleanInput(podcast.title)
        state.metrics.recordCleanInput(podcast.description)
        state.preparedPodcasts[episode.podcastID] = PreparedPodcastText(
          sourceTitle: podcast.title,
          sourceDescription: podcast.description,
          cleaned: cleaned
        )
        state.podcastVectors.removeValue(forKey: episode.podcastID)
        cleanedPodcast = cleaned
      } else {
        state.preparedPodcasts.removeValue(forKey: episode.podcastID)
        state.podcastVectors.removeValue(forKey: episode.podcastID)
        cleanedPodcast = nil
      }
      state.metrics.cleaningDuration += clockNow() - cleaningStartedAt

      let hashingStartedAt = clockNow()
      let hash = fullSourceHash(
        cleanedEpisode: cleanedEpisode,
        cleanedPodcast: cleanedPodcast
      )
      state.metrics.hashingDuration += clockNow() - hashingStartedAt

      let needsRecompute =
        existingEmbedding == nil
        || existingEmbedding?.sourceHash != hash
        || existingEmbedding?.embeddingRevision != embedding.revision

      guard needsRecompute else {
        verifiedOnlyEpisodeIDs.append(episode.id)
        succeededEpisodeIDs.append(episode.id)
        continue
      }

      let workStartedAt: ContinuousClock.Instant?
      if let pacer {
        do {
          workStartedAt = try await pacer.waitBeforeNextWork()
        } catch let error as CancellationError {
          caughtCancellation = error
          break
        } catch {
          return ChunkResult(
            failedEpisodeCount: failedEpisodeCount,
            state: state,
            outcome: .failed(error)
          )
        }
      } else {
        workStartedAt = nil
      }

      // One bad episode mustn't abort the BG pass. Cancellation breaks out of
      // the loop so the post-loop flush still runs.
      do {
        let embeddingStartedAt = clockNow()
        defer {
          state.metrics.embeddingDuration += clockNow() - embeddingStartedAt
        }
        let unsavedEpisode = try await queueSpeedDiagnostics.measure(.embeddings, work: 1) {
          let podcastVector: [Float]?
          if let cached = state.podcastVectors[episode.podcastID] {
            podcastVector = cached
          } else {
            let resolved = try await resolvePodcastVector(
              podcast: podcast,
              cleanedPodcast: cleanedPodcast,
              embedding: embedding,
              cachedEmbedding: podcastEmbeddings[id: episode.podcastID]
            )
            podcastVector = resolved.vector
            if let fresh = resolved.fresh {
              pendingPodcastEmbeddings.append(fresh)
            }
            state.podcastVectors[episode.podcastID] = podcastVector
          }

          return try await buildUnsavedEpisodeEmbedding(
            episode,
            cleanedEpisode: cleanedEpisode,
            hash: hash,
            embedding: embedding,
            podcastVector: podcastVector,
            verificationDate: verificationDate
          )
        }
        pendingEpisodeEmbeddings.append(unsavedEpisode)
        succeededEpisodeIDs.append(episode.id)
      } catch let error as CancellationError {
        if let pacer, let workStartedAt {
          await pacer.recordWork(since: workStartedAt)
        }
        caughtCancellation = error
        break
      } catch {
        if let pacer, let workStartedAt {
          await pacer.recordWork(since: workStartedAt)
        }
        failedEpisodeCount += 1
        failedEpisodeIDs.append(episode.id)
        Self.log.caughtError(
          "Failed to embed episode \(episode.toString); continuing batch",
          error,
          level: .notice
        )
        continue
      }
      if let pacer, let workStartedAt {
        await pacer.recordWork(since: workStartedAt)
      }
    }

    let pendingWrites = PendingEmbeddingWrites(
      podcastEmbeddings: pendingPodcastEmbeddings,
      episodeEmbeddings: pendingEpisodeEmbeddings,
      verifiedOnlyEpisodeIDs: verifiedOnlyEpisodeIDs,
      verificationDate: verificationDate,
      failedEpisodeIDs: failedEpisodeIDs,
      succeededEpisodeIDs: succeededEpisodeIDs,
      pipelineVersion: EmbeddingPipelineVersion(embeddingRevision: embedding.revision)
    )
    // A fresh task lets cancellation-aware database writers persist the
    // completed portion even if cancellation arrives during the flush.
    let newlyQuarantinedCount: Int
    do {
      let writeStartedAt = clockNow()
      defer {
        state.metrics.databaseDuration += clockNow() - writeStartedAt
      }
      newlyQuarantinedCount = try await Task {
        try await flush(pendingWrites, to: recommendationRepo)
      }
      .value
    } catch {
      return ChunkResult(
        failedEpisodeCount: failedEpisodeCount,
        state: state,
        outcome: .failed(error)
      )
    }
    if newlyQuarantinedCount > 0 {
      Self.log.notice(
        "Quarantined \(newlyQuarantinedCount) episode embedding failures after repeated attempts"
      )
    }

    let outcome: ChunkOutcome
    if let caughtCancellation {
      outcome = .failed(caughtCancellation)
    } else {
      outcome = .completed
    }
    return ChunkResult(
      failedEpisodeCount: failedEpisodeCount,
      state: state,
      outcome: outcome
    )
  }

  private static func flush(
    _ pending: PendingEmbeddingWrites,
    to recommendationRepo: any Recommending
  ) async throws -> Int {
    try await recommendationRepo.upsertPodcastEmbeddings(pending.podcastEmbeddings)
    try await recommendationRepo.upsertEmbeddings(pending.episodeEmbeddings)
    try await recommendationRepo.touchEmbeddingVerification(
      forEpisodeIDs: pending.verifiedOnlyEpisodeIDs,
      at: pending.verificationDate
    )
    return try await recommendationRepo.updateEmbeddingFailureState(
      failedEpisodeIDs: pending.failedEpisodeIDs,
      succeededEpisodeIDs: pending.succeededEpisodeIDs,
      pipelineVersion: pending.pipelineVersion
    )
  }

  // MARK: - Unsaved Embedding

  // Mirrors the saved-side recipe so an unsaved row scores against the same
  // vector space.
  //
  // The podcast-context vector is identical for every episode of a feed, so a
  // batch caller computes it once and threads it through episodeEmbeddingVector
  // instead of re-embedding the podcast title/description per episode.
  @concurrent public static func podcastContextVector(
    for unsavedPodcast: UnsavedPodcast,
    embedding: ContextualEmbedding
  ) async throws -> [Float]? {
    await embedding.loadAssetsIfAvailable()
    let cleanedTitle = cleanText(unsavedPodcast.title)
    guard !cleanedTitle.isEmpty else { return nil }
    return try await computePodcastVector(
      cleanedTitle: cleanedTitle,
      cleanedDescription: cleanText(unsavedPodcast.description),
      embedding: embedding
    )
  }

  @concurrent public static func episodeEmbeddingVector(
    for unsavedEpisode: UnsavedEpisode,
    podcastVector: [Float]?,
    embedding: ContextualEmbedding
  ) async throws -> [Float] {
    try await computeEpisodeEmbedding(
      cleanedTitle: cleanText(unsavedEpisode.title),
      cleanedDescription: cleanText(unsavedEpisode.description ?? ""),
      embedding: embedding,
      podcastVector: podcastVector
    )
  }

  // MARK: - Helpers

  // `fresh` is non-nil when a new row needs to be persisted; the caller
  // batches it with the chunk's pending writes.
  private static func resolvePodcastVector(
    podcast: Podcast?,
    cleanedPodcast: CleanedEmbeddingText?,
    embedding: ContextualEmbedding,
    cachedEmbedding: PodcastEmbedding?
  ) async throws -> (vector: [Float]?, fresh: UnsavedPodcastEmbedding?) {
    guard let podcast, let cleanedPodcast else { return (nil, nil) }

    guard !cleanedPodcast.title.isEmpty else {
      Self.log.debug("Skipping podcast vector: empty title for podcast \(podcast.id)")
      return (nil, nil)
    }

    let hash = podcastSourceHash(
      cleanedTitle: cleanedPodcast.title,
      cleanedDescription: cleanedPodcast.description
    )

    if let cached = cachedEmbedding,
      cached.sourceHash == hash,
      cached.embeddingRevision == embedding.revision
    {
      return (cached.floatVector, nil)
    }

    let normalized = try await computePodcastVector(
      cleanedTitle: cleanedPodcast.title,
      cleanedDescription: cleanedPodcast.description,
      embedding: embedding
    )

    let fresh = UnsavedPodcastEmbedding(
      podcastId: podcast.id,
      vector: UnsavedPodcastEmbedding.vectorData(from: normalized),
      sourceHash: hash,
      embeddingRevision: embedding.revision,
      dimension: normalized.count
    )
    return (normalized, fresh)
  }

  private static func computePodcastVector(
    cleanedTitle: String,
    cleanedDescription: String,
    embedding: ContextualEmbedding
  ) async throws -> [Float] {
    let titleVector = try await embedding.vector(for: cleanedTitle)
    let descriptionText = cleanedDescription.isEmpty ? cleanedTitle : cleanedDescription
    let descriptionVector = try await embedding.vector(for: descriptionText)

    let blended = VectorMath.weightedAverage(
      titleVector,
      weight1: podcastTitleWeight,
      descriptionVector,
      weight2: podcastDescriptionWeight
    )
    return VectorMath.normalize(blended)
  }

  private static func buildUnsavedEpisodeEmbedding(
    _ episode: EmbeddingSourceEpisode,
    cleanedEpisode: CleanedEmbeddingText,
    hash: String,
    embedding: ContextualEmbedding,
    podcastVector: [Float]?,
    verificationDate: Date
  ) async throws -> UnsavedEpisodeEmbedding {
    let vector = try await computeEpisodeEmbedding(
      cleanedTitle: cleanedEpisode.title,
      cleanedDescription: cleanedEpisode.description,
      embedding: embedding,
      podcastVector: podcastVector
    )

    return UnsavedEpisodeEmbedding(
      episodeId: episode.id,
      vector: UnsavedEpisodeEmbedding.vectorData(from: vector),
      sourceHash: hash,
      embeddingRevision: embedding.revision,
      recipeVersion: recipeVersion,
      dimension: vector.count,
      verificationDate: verificationDate
    )
  }

  public static func computeEpisodeEmbedding(
    cleanedTitle: String,
    cleanedDescription: String,
    embedding: ContextualEmbedding,
    podcastVector: [Float]?
  ) async throws -> [Float] {
    var episodeVector: [Float]
    switch (cleanedTitle.isEmpty, cleanedDescription.isEmpty) {
    case (true, true):
      throw EmbeddingError.noResult
    case (false, true):
      episodeVector = try await embedding.vector(for: cleanedTitle)
    case (true, false):
      episodeVector = try await embedding.vector(for: cleanedDescription)
    case (false, false):
      episodeVector = VectorMath.weightedAverage(
        try await embedding.vector(for: cleanedTitle),
        weight1: titleWeight,
        try await embedding.vector(for: cleanedDescription),
        weight2: descriptionWeight
      )
    }

    if let podcastVector {
      episodeVector = VectorMath.weightedAverage(
        episodeVector,
        weight1: episodeBlendWeight,
        podcastVector,
        weight2: podcastBlendWeight
      )
    }

    return VectorMath.normalize(episodeVector)
  }

  private static func fullSourceHash(
    cleanedEpisode: CleanedEmbeddingText,
    cleanedPodcast: CleanedEmbeddingText?
  ) -> String {
    let components = [
      "r\(recipeVersion)",
      cleanedEpisode.title,
      cleanedEpisode.description,
      cleanedPodcast?.title ?? "",
      cleanedPodcast?.description ?? "",
    ]
    return components.joined(separator: "\u{1F}").sha256()
  }

  private static func podcastSourceHash(
    cleanedTitle: String,
    cleanedDescription: String
  ) -> String {
    let components = [
      "r\(recipeVersion)",
      cleanedTitle,
      cleanedDescription,
    ]
    return components.joined(separator: "\u{1F}").sha256()
  }

  private static func logBatchTelemetry(
    outcome: BatchOutcome,
    state: BatchState,
    failedEpisodeCount: Int,
    wallDuration: Duration
  ) {
    let message = batchTelemetryMessage(
      outcome: outcome,
      state: state,
      failedEpisodeCount: failedEpisodeCount,
      wallDuration: wallDuration
    )
    Self.log.info("\(message)")
  }

  private static func batchTelemetryMessage(
    outcome: BatchOutcome,
    state: BatchState,
    failedEpisodeCount: Int,
    wallDuration: Duration
  ) -> String {
    let metrics = state.metrics
    return """
      embeddingTelemetry event=\(outcome.event) outcome=\(outcome.rawValue) \
      episodes=\(metrics.episodeCount) uniquePodcasts=\(metrics.podcastIDs.count) \
      failedEpisodes=\(failedEpisodeCount) cleanInputs=\(metrics.cleanInputCount) \
      inputBytes=\(metrics.inputByteCount) maxInputBytes=\(metrics.maximumInputByteCount) \
      cleaningSeconds=\(metrics.cleaningDuration.asTimeInterval) \
      hashingSeconds=\(metrics.hashingDuration.asTimeInterval) \
      embeddingSeconds=\(metrics.embeddingDuration.asTimeInterval) \
      databaseSeconds=\(metrics.databaseDuration.asTimeInterval) \
      wallSeconds=\(wallDuration.asTimeInterval)
      """
  }

  public static func cleanText(_ text: String) -> String {
    // Decode entities first so e.g. `&lt;script&gt;` becomes `<script>` and
    // is then stripped by the tag pass.
    var result = prefixWithinCleanTextByteLimit(text).decodingHTMLEntities().strippingHTMLTags()
    unsafe result.replace(urlRegex, with: "")
    unsafe result.replace(Timestamp.regex, with: "")
    unsafe result.replace(whitespaceRunRegex, with: " ")
    return result.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func prefixWithinCleanTextByteLimit(_ text: String) -> String {
    let utf8 = text.utf8
    guard
      var end = utf8.index(utf8.startIndex, offsetBy: cleanTextByteLimit, limitedBy: utf8.endIndex)
    else { return text }
    while end.samePosition(in: text.unicodeScalars) == nil {
      end = utf8.index(before: end)
    }
    return String(text.unicodeScalars[..<end])
  }
}
