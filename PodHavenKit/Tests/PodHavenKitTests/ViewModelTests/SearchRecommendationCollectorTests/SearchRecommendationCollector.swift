// Copyright Justin Bishop, 2026

import PodHavenData

// Test convenience mirroring the active-source picks. Production reads
// `picks(for:)` and `bannerState` directly, so this lives in the test target.
extension SearchRecommendationCollector {
  var visiblePicks: [ScoredEpisode] {
    guard let activeSource else { return [] }
    return picks(for: activeSource)
  }
}
