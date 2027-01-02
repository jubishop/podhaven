// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKitTesting
import Testing

@testable import PodHaven

// Numerical correctness tests for `RecommendationRepo.whiteningTransform`. The
// single-pass `Cov = E[xxᵀ] - μμᵀ` reformulation is the most fragile piece of
// the recommendation efficiency rewrite — these lock in the math against a
// handcrafted corpus where the expected mean and dominant direction are known
// by construction.
@Suite("Whitening repo tests", .container)
class WhiteningRepoTests {
  @DynamicInjected(\.recommendationRepo) private var recommendationRepo
  @DynamicInjected(\.repo) private var repo

  private func seedEmbedding(
    _ vector: [Float],
    revision: Int = 1,
    recipeVersion: Int = EmbeddingService.recipeVersion
  ) async throws {
    let podcastEpisode = try #require(
      try await repo
        .upsertPodcastEpisodes([
          UnsavedPodcastEpisode(
            unsavedPodcast: try Create.unsavedPodcast(),
            unsavedEpisode: try Create.unsavedEpisode()
          )
        ])
        .first
    )
    let unsaved = UnsavedEpisodeEmbedding(
      episodeId: podcastEpisode.episode.id,
      vector: UnsavedEpisodeEmbedding.vectorData(from: vector),
      sourceHash: "hash-\(UUID().uuidString)",
      embeddingRevision: revision,
      recipeVersion: recipeVersion,
      dimension: vector.count,
      verificationDate: Date()
    )
    try await recommendationRepo.upsertEmbeddings([unsaved])
  }

  @Test("mean-only transform computes corpus mean")
  func meanOnlyComputesAverage() async throws {
    try await seedEmbedding([1, 0, 0])
    try await seedEmbedding([0, 1, 0])
    try await seedEmbedding([0, 0, 1])

    let transform = try #require(
      await recommendationRepo.whiteningTransform(embeddingRevision: 1, principalComponentCount: 0)
    )
    let expected: [Float] = [1.0 / 3, 1.0 / 3, 1.0 / 3]
    for (i, x) in transform.mean.enumerated() {
      #expect(abs(x - expected[i]) < 0.0001)
    }
    #expect(transform.principalComponents.isEmpty)
  }

  @Test("k=1 recovers the dominant variance direction")
  func topPCMatchesEngineeredVariance() async throws {
    // Construct a corpus with high variance along the x-axis (alternating
    // +/-1) and zero variance elsewhere. The dominant PC must be ±[1, 0, 0].
    for _ in 0..<8 {
      try await seedEmbedding([1, 0, 0])
      try await seedEmbedding([-1, 0, 0])
    }

    let transform = try #require(
      await recommendationRepo.whiteningTransform(embeddingRevision: 1, principalComponentCount: 1)
    )
    #expect(transform.principalComponents.count == 1)
    let pc = transform.principalComponents[0]
    #expect(abs(abs(pc[0]) - 1.0) < 0.01)
    #expect(abs(pc[1]) < 0.01)
    #expect(abs(pc[2]) < 0.01)
  }

  @Test("empty corpus returns nil")
  func emptyCorpusReturnsNil() async throws {
    let transform = try await recommendationRepo.whiteningTransform(
      embeddingRevision: 1,
      principalComponentCount: 0
    )
    #expect(transform == nil)
  }

  // Power iteration seeds v with [1, 0, …, 0]; once deflation drives Cov to
  // zero, the next iteration's `Cov·v` is also zero. Without explicit
  // null-seed handling, that produced a duplicate axis-aligned "eigenvector"
  // rather than truncating to the rank actually present.
  @Test("rank-deficient corpus truncates PCs rather than padding with garbage")
  func topKEigenvectorsTruncatesOnRankDeficiency() async throws {
    for _ in 0..<8 {
      try await seedEmbedding([1, 0, 0])
      try await seedEmbedding([-1, 0, 0])
    }

    let transform = try #require(
      await recommendationRepo.whiteningTransform(embeddingRevision: 1, principalComponentCount: 2)
    )
    #expect(transform.principalComponents.count == 1)
  }

  @Test("embeddings whose dimension differs from the corpus are skipped")
  func mismatchedDimensionsAreSkipped() async throws {
    try await seedEmbedding([1, 0, 0])
    try await seedEmbedding([0, 1, 0])
    try await seedEmbedding([0, 0, 1])
    try await seedEmbedding([5, 5])
    try await seedEmbedding([5, 5, 5, 5])

    let transform = try #require(
      await recommendationRepo.whiteningTransform(embeddingRevision: 1, principalComponentCount: 1)
    )
    #expect(transform.mean.count == 3)
    for x in transform.mean {
      #expect(abs(x - 1.0 / 3) < 0.0001)
    }
    #expect(transform.principalComponents.allSatisfy { $0.count == 3 })
  }

  @Test("embeddings from other revisions are excluded")
  func otherRevisionsAreExcluded() async throws {
    try await seedEmbedding([9, 9, 9, 9], revision: 1)
    try await seedEmbedding([1, 0, 0], revision: 2)
    try await seedEmbedding([0, 1, 0], revision: 2)
    try await seedEmbedding([0, 0, 1], revision: 2)

    let transform = try #require(
      await recommendationRepo.whiteningTransform(
        embeddingRevision: 2,
        principalComponentCount: 0
      )
    )
    #expect(transform.mean.count == 3)
    for x in transform.mean {
      #expect(abs(x - 1.0 / 3) < 0.0001)
    }
  }

  @Test("embeddings from older recipes of the revision are included")
  func olderRecipesAreIncluded() async throws {
    try await seedEmbedding([1, 0, 0])
    try await seedEmbedding([0, 1, 0], recipeVersion: EmbeddingService.recipeVersion - 1)
    try await seedEmbedding([0, 0, 1], recipeVersion: EmbeddingService.recipeVersion - 1)

    let transform = try #require(
      await recommendationRepo.whiteningTransform(embeddingRevision: 1, principalComponentCount: 0)
    )
    #expect(transform.mean.count == 3)
    for x in transform.mean {
      #expect(abs(x - 1.0 / 3) < 0.0001)
    }
  }
}
