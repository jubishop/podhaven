// Copyright Justin Bishop, 2026

import Foundation
import PodHavenData

extension RecommendationEngine {
  // Highest score first, with the higher episode ID first among equal scores.
  func rankedEpisodeIDs(
    for candidates: [CandidateEpisode],
    limit: Int = .max
  ) async throws -> [Episode.ID] {
    try await unscaledRecommendationScores(for: candidates)
      .sorted { $0.value == $1.value ? $0.key > $1.key : $0.value > $1.value }
      .prefix(limit)
      .map(\.key)
  }
}
