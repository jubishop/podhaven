// Copyright Justin Bishop, 2026

import Foundation

struct NewEpisodeAutomation: Sendable {
  let podcast: Podcast
  // Newest first.
  let episodes: [Episode]
  let jobs: Set<NewEpisodeAutomationJob>

  func episodes(awaiting kind: NewEpisodeAutomationJob.Kind) -> [Episode] {
    episodes.filter { jobs.contains(NewEpisodeAutomationJob(episodeId: $0.id, kind: kind)) }
  }
}
