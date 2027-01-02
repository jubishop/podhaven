// Copyright Justin Bishop, 2026

public import FactoryKit
public import Foundation
import GRDB
public import IdentifiedCollections
public import PodHavenData
public import PodHavenKit
public import Tagged

extension Container {
  public var fakeRecommendationRepo: Factory<FakeRecommendationRepo> {
    Factory(self) { FakeRecommendationRepo(self.makeRecommendationRepo()) }.scope(.cached)
  }
}

public struct FakeRecommendationRepo: Sendable, FakeCallable, Recommending {
  public let callOrder = ThreadSafe<Int>(0)
  public let callsByType = ThreadSafe<[ObjectIdentifier: [any MethodCalling]]>([:])

  // One-shot error to throw from the next `embedding(for:)` call so tests can
  // pin down how scoring surfaces handle transient embedding-fetch failures.
  // Cleared on use so the next call reaches the real repo.
  public let embeddingFetchError = ThreadSafe<(any Error)?>(nil)

  // One-shot error to throw from the next `upsertEmbeddings(_:)` call so
  // service tests can verify batch-level failure handling after vector work.
  public let embeddingUpsertError = ThreadSafe<(any Error)?>(nil)

  // One-shot failure producer for the next episode hydration. The producer
  // lets timing tests advance their injected clock before returning the error.
  public let episodeHydrationError = ThreadSafe<(@Sendable () -> any Error)?>(nil)

  // `completedCandidateEpisodesFetchCount` counts `candidateEpisodes(for:)`
  // fetches that returned, a parked one only once released.
  public let candidateEpisodesFetchHold = CallHold()
  public let completedCandidateEpisodesFetchCount = ThreadSafe<Int>(0)

  // One-shot suspend for the next matching `embeddings(for:)` call so tests
  // can interleave state changes with an in-flight scoring pass.
  //
  // `pendingRelease` closes a TOCTOU window: the gated call's `shouldGate`
  // decision and its `pendingContinuation` installation happen in two
  // separate locked regions, so a `releaseEmbeddingsGate()` arriving in
  // between would otherwise see a nil continuation and the gated call
  // would suspend forever. With `pendingRelease`, an early release is
  // recorded under lock and the next suspend resumes immediately.
  public struct EmbeddingsGateState: Sendable {
    public var armedTarget: Set<Episode.ID>?
    public var pendingContinuation: CheckedContinuation<Void, Never>?
    public var pendingRelease: Bool = false
    public var didSuspend: Bool = false
    public var finished = AsyncLatch<Void>()
  }
  public let embeddingsGateState = ThreadSafe<EmbeddingsGateState>(EmbeddingsGateState())

  // Pulses after each `embeddings(for:)` read lands in the call record, so
  // `awaitEmbeddingsRead` wakes on reads instead of polling.
  private let embeddingsReadRecorded = Broadcast<Void>(())

  public struct EmbeddingUpsertGateState: Sendable {
    public var armed = false
    public var pendingContinuation: CheckedContinuation<Void, Never>?
    public var pendingRelease = false
    public var didSuspend = false
  }
  public let embeddingUpsertGateState = ThreadSafe<EmbeddingUpsertGateState>(
    EmbeddingUpsertGateState()
  )

  // Sibling gate for `allScoringContextInputs` so tests can suspend an
  // in-flight cache rebuild the same way the embeddings gate suspends an
  // in-flight scoring pass. The same `pendingRelease` TOCTOU guard applies.
  public struct ScoringContextInputsGateState: Sendable {
    public var armed: Bool = false
    public var pendingContinuation: CheckedContinuation<Void, Never>?
    public var pendingRelease: Bool = false
    public var didSuspend: Bool = false
  }
  public let scoringContextInputsGateState = ThreadSafe<ScoringContextInputsGateState>(
    ScoringContextInputsGateState()
  )

  private let recommendationRepo: any Recommending

  public init(_ recommendationRepo: any Recommending) {
    self.recommendationRepo = recommendationRepo
  }

  // MARK: - Embeddings Gate (test-facing)

  public func armEmbeddingsGate(matching ids: Set<Episode.ID>) {
    // Resume any continuation left over from a previous arm so a re-arm
    // doesn't leak the prior suspended call. The previous gated task would
    // otherwise wedge forever once `pendingContinuation` is overwritten by
    // the next gated invocation.
    let stale = embeddingsGateState { state -> CheckedContinuation<Void, Never>? in
      let pending = state.pendingContinuation
      state.pendingContinuation = nil
      state.pendingRelease = false
      state.armedTarget = ids
      state.didSuspend = false
      state.finished = AsyncLatch()
      return pending
    }
    stale?.resume()
  }

  public func releaseEmbeddingsGate() {
    let continuation = embeddingsGateState { state -> CheckedContinuation<Void, Never>? in
      if let pending = state.pendingContinuation {
        state.pendingContinuation = nil
        return pending
      }
      // Race with an in-flight gated call that's decided to suspend but
      // hasn't yet installed its continuation. Record the release so the
      // upcoming suspend resumes immediately.
      state.pendingRelease = true
      return nil
    }
    continuation?.resume()
  }

  public var isEmbeddingsGateSuspended: Bool {
    embeddingsGateState { state in
      state.didSuspend && state.pendingContinuation != nil
    }
  }

  // Returns once the gated call has returned or thrown.
  public func awaitEmbeddingsGateFinished() async throws {
    try await embeddingsGateState { $0.finished }.wait()
  }

  // MARK: - Embeddings Reads (test-facing)

  // Reads since the last `clearAllCalls()` whose ID set is exactly `ids`.
  public func embeddingsReadCount(matching ids: Set<Episode.ID>) -> Int {
    calls(of: MethodCall<[Episode.ID]>.self)
      .count { $0.methodName == "embeddings" && Set($0.parameters) == ids }
  }

  // Awaits a read since the last `clearAllCalls()` instead of a poll budget,
  // so callers need a time limit. It advances no time, so it never fires a
  // debounced pass.
  public func awaitEmbeddingsRead(matching ids: Set<Episode.ID>) async throws {
    for await _ in embeddingsReadRecorded.stream() where embeddingsReadCount(matching: ids) > 0 {
      return
    }
    throw WaitError.conditionUnmet("Expected an embeddings read of \(ids)")
  }

  // MARK: - Embedding Upsert Gate (test-facing)

  public func armEmbeddingUpsertGate() {
    let stale = embeddingUpsertGateState { state -> CheckedContinuation<Void, Never>? in
      let pending = state.pendingContinuation
      state.pendingContinuation = nil
      state.pendingRelease = false
      state.armed = true
      state.didSuspend = false
      return pending
    }
    stale?.resume()
  }

  public func releaseEmbeddingUpsertGate() {
    let continuation = embeddingUpsertGateState {
      state -> CheckedContinuation<Void, Never>? in
      if let pending = state.pendingContinuation {
        state.pendingContinuation = nil
        return pending
      }
      state.pendingRelease = true
      return nil
    }
    continuation?.resume()
  }

  public var isEmbeddingUpsertGateSuspended: Bool {
    embeddingUpsertGateState { state in
      state.didSuspend && state.pendingContinuation != nil
    }
  }

  // MARK: - Scoring Context Inputs Gate (test-facing)

  public func armScoringContextInputsGate() {
    let stale = scoringContextInputsGateState {
      state -> CheckedContinuation<Void, Never>? in
      let pending = state.pendingContinuation
      state.pendingContinuation = nil
      state.pendingRelease = false
      state.armed = true
      state.didSuspend = false
      return pending
    }
    stale?.resume()
  }

  public func releaseScoringContextInputsGate() {
    let continuation = scoringContextInputsGateState {
      state -> CheckedContinuation<Void, Never>? in
      if let pending = state.pendingContinuation {
        state.pendingContinuation = nil
        return pending
      }
      state.pendingRelease = true
      return nil
    }
    continuation?.resume()
  }

  public var isScoringContextInputsGateSuspended: Bool {
    scoringContextInputsGateState { state in
      state.didSuspend && state.pendingContinuation != nil
    }
  }

  // MARK: - Recommending

  public var db: any DatabaseReading { recommendationRepo.db }

  // MARK: - Recommendation Readers

  public func allCandidateEpisodes() async throws -> [CandidateEpisode] {
    recordCall(methodName: "allCandidateEpisodes", parameters: ())
    return try await recommendationRepo.allCandidateEpisodes()
  }

  public func candidateEpisodes(for episodeIDs: [Episode.ID]) async throws -> [CandidateEpisode] {
    recordCall(methodName: "candidateEpisodes", parameters: episodeIDs)
    let result = try await recommendationRepo.candidateEpisodes(for: episodeIDs)
    await candidateEpisodesFetchHold.park()
    completedCandidateEpisodesFetchCount { $0 += 1 }
    return result
  }

  public func waitForCandidateEpisodesFetchCompleted(count: Int) async throws {
    try await Wait.until(
      { completedCandidateEpisodesFetchCount() >= count },
      {
        """
        Expected at least \(count) completed candidate episode fetches, \
        got \(completedCandidateEpisodesFetchCount())
        """
      }
    )
  }

  public func allScoringContextInputs(
    pipelineVersion: EmbeddingPipelineVersion
  ) async throws -> ScoringContextInputs {
    recordCall(methodName: "allScoringContextInputs", parameters: pipelineVersion)
    let shouldGate: Bool = scoringContextInputsGateState { state -> Bool in
      guard state.armed else { return false }
      state.armed = false
      return true
    }
    if shouldGate {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let resumeImmediately = scoringContextInputsGateState { state -> Bool in
          if state.pendingRelease {
            state.pendingRelease = false
            state.didSuspend = true
            return true
          }
          state.pendingContinuation = continuation
          state.didSuspend = true
          return false
        }
        if resumeImmediately {
          continuation.resume()
        }
      }
    }
    return try await recommendationRepo.allScoringContextInputs(
      pipelineVersion: pipelineVersion
    )
  }

  public func whiteningTransform(
    embeddingRevision: Int,
    principalComponentCount: Int
  ) async throws -> WhiteningTransform? {
    recordCall(methodName: "whiteningTransform", parameters: principalComponentCount)
    return try await recommendationRepo.whiteningTransform(
      embeddingRevision: embeddingRevision,
      principalComponentCount: principalComponentCount
    )
  }

  // MARK: - Embedding Writers

  public func upsertEmbeddings(_ unsaved: [UnsavedEpisodeEmbedding]) async throws {
    recordCall(methodName: "upsertEmbeddings", parameters: unsaved.count)
    let shouldGate = embeddingUpsertGateState { state -> Bool in
      guard state.armed else { return false }
      state.armed = false
      return true
    }
    if shouldGate {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let resumeImmediately = embeddingUpsertGateState { state -> Bool in
          if state.pendingRelease {
            state.pendingRelease = false
            state.didSuspend = true
            return true
          }
          state.pendingContinuation = continuation
          state.didSuspend = true
          return false
        }
        if resumeImmediately {
          continuation.resume()
        }
      }
      try Task.checkCancellation()
    }
    if let error = embeddingUpsertError({ pending in
      let captured = pending
      pending = nil
      return captured
    }) {
      throw error
    }
    try await recommendationRepo.upsertEmbeddings(unsaved)
  }

  public func upsertPodcastEmbeddings(_ unsaved: [UnsavedPodcastEmbedding]) async throws {
    recordCall(methodName: "upsertPodcastEmbeddings", parameters: unsaved.count)
    try await recommendationRepo.upsertPodcastEmbeddings(unsaved)
  }

  public func touchEmbeddingVerification(
    forEpisodeIDs episodeIDs: [Episode.ID],
    at date: Date
  ) async throws {
    recordCall(methodName: "touchEmbeddingVerification", parameters: episodeIDs.count)
    try await recommendationRepo.touchEmbeddingVerification(
      forEpisodeIDs: episodeIDs,
      at: date
    )
  }

  public func updateEmbeddingFailureState(
    failedEpisodeIDs: [Episode.ID],
    succeededEpisodeIDs: [Episode.ID],
    pipelineVersion: EmbeddingPipelineVersion
  ) async throws -> Int {
    recordCall(methodName: "updateEmbeddingFailureState", parameters: failedEpisodeIDs.count)
    return try await recommendationRepo.updateEmbeddingFailureState(
      failedEpisodeIDs: failedEpisodeIDs,
      succeededEpisodeIDs: succeededEpisodeIDs,
      pipelineVersion: pipelineVersion
    )
  }

  // MARK: - Embedding Readers

  public func embedding(for episodeID: Episode.ID) async throws -> EpisodeEmbedding? {
    recordCall(methodName: "embedding", parameters: episodeID)
    if let error = embeddingFetchError({ pending in
      let captured = pending
      pending = nil
      return captured
    }) {
      throw error
    }
    return try await recommendationRepo.embedding(for: episodeID)
  }

  public func embeddings(for episodeIDs: [Episode.ID]) async throws
    -> IdentifiedArray<Episode.ID, EpisodeEmbedding>
  {
    recordCall(methodName: "embeddings", parameters: episodeIDs)
    embeddingsReadRecorded.new(())
    let gateFinished: AsyncLatch<Void>? = embeddingsGateState { state in
      guard let target = state.armedTarget, Set(episodeIDs) == target else { return nil }
      state.armedTarget = nil
      return state.finished
    }
    defer { gateFinished?.open() }
    if gateFinished != nil {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let resumeImmediately = embeddingsGateState { state -> Bool in
          if state.pendingRelease {
            state.pendingRelease = false
            state.didSuspend = true
            return true
          }
          state.pendingContinuation = continuation
          state.didSuspend = true
          return false
        }
        if resumeImmediately {
          continuation.resume()
        }
      }
    }
    return try await recommendationRepo.embeddings(for: episodeIDs)
  }

  public func podcastEmbedding(for podcastID: Podcast.ID) async throws -> PodcastEmbedding? {
    recordCall(methodName: "podcastEmbedding", parameters: podcastID)
    return try await recommendationRepo.podcastEmbedding(for: podcastID)
  }

  public func podcastEmbeddings(for podcastIDs: [Podcast.ID]) async throws
    -> IdentifiedArray<Podcast.ID, PodcastEmbedding>
  {
    recordCall(methodName: "podcastEmbeddings", parameters: podcastIDs)
    return try await recommendationRepo.podcastEmbeddings(for: podcastIDs)
  }

  public func podcasts(for podcastIDs: [Podcast.ID]) async throws -> IdentifiedArrayOf<Podcast> {
    recordCall(methodName: "podcasts", parameters: podcastIDs)
    return try await recommendationRepo.podcasts(for: podcastIDs)
  }

  public func episodes(for episodeIDs: [Episode.ID]) async throws -> [EmbeddingSourceEpisode] {
    recordCall(methodName: "episodes", parameters: episodeIDs)
    if let makeError = episodeHydrationError({ pending in
      let captured = pending
      pending = nil
      return captured
    }) {
      throw makeError()
    }
    return try await recommendationRepo.episodes(for: episodeIDs)
  }

  public func randomEpisodes(limit: Int) async throws -> [EmbeddingSourceEpisode] {
    recordCall(methodName: "randomEpisodes", parameters: limit)
    return try await recommendationRepo.randomEpisodes(limit: limit)
  }

  public func episodesNeedingEmbeddings(
    pipelineVersion: EmbeddingPipelineVersion,
    verifiedBefore: Date? = nil,
    limit: Int? = nil
  ) async throws -> [Episode.ID] {
    recordCall(
      methodName: "episodesNeedingEmbeddings",
      parameters: (pipelineVersion.embeddingRevision, verifiedBefore)
    )
    return try await recommendationRepo.episodesNeedingEmbeddings(
      pipelineVersion: pipelineVersion,
      verifiedBefore: verifiedBefore,
      limit: limit
    )
  }
}
