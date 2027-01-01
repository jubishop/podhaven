// Copyright Justin Bishop, 2026

import Foundation

public struct NewEpisodeAutomation: Sendable {
  public let podcast: Podcast
  // Newest first.
  public let episodes: [Episode]
  public let jobs: Set<NewEpisodeAutomationJob>

  public init(podcast: Podcast, episodes: [Episode], jobs: Set<NewEpisodeAutomationJob>) {
    self.podcast = podcast
    self.episodes = episodes
    self.jobs = jobs
  }

  public func episodes(awaiting kind: NewEpisodeAutomationJob.Kind) -> [Episode] {
    episodes.filter { jobs.contains(NewEpisodeAutomationJob(episodeId: $0.id, kind: kind)) }
  }
}
