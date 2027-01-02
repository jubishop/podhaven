// Copyright Justin Bishop, 2026

public import Foundation
import GRDB
public import IdentifiedCollections
public import Tagged

public protocol Recommending: Sendable {
  var db: any DatabaseReading { get }

  // MARK: - Recommendation Readers

  func allCandidateEpisodes() async throws -> [CandidateEpisode]
  func candidateEpisodes(for episodeIDs: [Episode.ID]) async throws -> [CandidateEpisode]
  func allScoringContextInputs(
    pipelineVersion: EmbeddingPipelineVersion
  ) async throws -> ScoringContextInputs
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

  func embedding(for episodeID: Episode.ID) async throws -> EpisodeEmbedding?
  func embeddings(for episodeIDs: [Episode.ID]) async throws
    -> IdentifiedArray<Episode.ID, EpisodeEmbedding>
  func podcastEmbedding(for podcastID: Podcast.ID) async throws -> PodcastEmbedding?
  func podcastEmbeddings(for podcastIDs: [Podcast.ID]) async throws
    -> IdentifiedArray<Podcast.ID, PodcastEmbedding>
  func podcasts(for podcastIDs: [Podcast.ID]) async throws -> IdentifiedArrayOf<Podcast>
  func episodes(for episodeIDs: [Episode.ID]) async throws -> [EmbeddingSourceEpisode]
  func randomEpisodes(limit: Int) async throws -> [EmbeddingSourceEpisode]
  func episodesNeedingEmbeddings(
    pipelineVersion: EmbeddingPipelineVersion,
    verifiedBefore: Date?,
    limit: Int?
  ) async throws -> [Episode.ID]
}

extension Recommending {
  public func episodesNeedingEmbeddings(
    pipelineVersion: EmbeddingPipelineVersion,
    verifiedBefore: Date?
  ) async throws -> [Episode.ID] {
    try await episodesNeedingEmbeddings(
      pipelineVersion: pipelineVersion,
      verifiedBefore: verifiedBefore,
      limit: nil
    )
  }

  public func episodesNeedingEmbeddings(
    revision: Int,
    verifiedBefore: Date? = nil,
    limit: Int? = nil
  ) async throws -> [Episode.ID] {
    try await episodesNeedingEmbeddings(
      pipelineVersion: EmbeddingPipelineVersion(embeddingRevision: revision),
      verifiedBefore: verifiedBefore,
      limit: limit
    )
  }
}
