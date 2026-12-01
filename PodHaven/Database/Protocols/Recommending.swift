// Copyright Justin Bishop, 2026

import Foundation
import GRDB
import IdentifiedCollections
import Tagged

protocol Recommending: Sendable {
  var db: AppDB.Reader { get }

  // MARK: - Recommendation Readers

  func allRatedEpisodes() async throws -> [SignalEpisode]
  func allUnratedListenedEpisodes() async throws -> [PartialSignal]
  func allCandidateEpisodes() async throws -> [CandidateEpisode]
  func candidateEpisodes(for episodeIDs: [Episode.ID]) async throws -> [CandidateEpisode]
  func allScoringContextInputs(embeddingRevision: Int) async throws -> ScoringContextInputs
  func whiteningTransform(
    embeddingRevision: Int,
    principalComponentCount: Int
  ) async throws -> WhiteningTransform?

  // MARK: - Embedding Writers

  func upsertEmbeddings(_ unsaved: [UnsavedEpisodeEmbedding]) async throws
  func upsertPodcastEmbeddings(_ unsaved: [UnsavedPodcastEmbedding]) async throws
  func touchEmbeddingVerification(
    forEpisodeIDs episodeIDs: [Episode.ID],
    at date: Date
  ) async throws
  func updateEmbeddingFailureState(
    failedEpisodeIDs: [Episode.ID],
    succeededEpisodeIDs: [Episode.ID],
    pipelineVersion: EmbeddingPipelineVersion
  ) async throws -> Int

  // MARK: - Embedding Readers

  func hasEmbeddings() async throws -> Bool
  func embedding(for episodeID: Episode.ID) async throws -> EpisodeEmbedding?
  func embeddings(for episodeIDs: [Episode.ID]) async throws
    -> IdentifiedArray<Episode.ID, EpisodeEmbedding>
  func podcastEmbedding(for podcastID: Podcast.ID) async throws -> PodcastEmbedding?
  func podcastEmbeddings(for podcastIDs: [Podcast.ID]) async throws
    -> IdentifiedArray<Podcast.ID, PodcastEmbedding>
  func podcasts(for podcastIDs: [Podcast.ID]) async throws -> IdentifiedArrayOf<Podcast>
  func episodes(for episodeIDs: [Episode.ID]) async throws -> [EmbeddingSourceEpisode]
  func episodesNeedingEmbeddings(
    pipelineVersion: EmbeddingPipelineVersion,
    verifiedBefore: Date?,
    limit: Int?
  ) async throws -> [Episode.ID]
}

extension Recommending {
  func episodesNeedingEmbeddings(
    pipelineVersion: EmbeddingPipelineVersion,
    verifiedBefore: Date?
  ) async throws -> [Episode.ID] {
    try await episodesNeedingEmbeddings(
      pipelineVersion: pipelineVersion,
      verifiedBefore: verifiedBefore,
      limit: nil
    )
  }

  func episodesNeedingEmbeddings(
    revision: Int,
    verifiedBefore: Date? = nil,
    limit: Int? = nil
  ) async throws -> [Episode.ID] {
    try await episodesNeedingEmbeddings(
      pipelineVersion: EmbeddingPipelineVersion(
        embeddingRevision: revision,
        recipeVersion: EmbeddingService.recipeVersion
      ),
      verifiedBefore: verifiedBefore,
      limit: limit
    )
  }
}
