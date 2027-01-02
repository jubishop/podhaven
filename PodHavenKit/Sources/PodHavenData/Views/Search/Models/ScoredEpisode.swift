// Copyright Justin Bishop, 2026

import Foundation

// MARK: - ScoredEpisode

// A discovery pick that cleared the score floor, tagged with the cache-entry
// feedURL that owns it. The currency between the pipeline runner, the
// collector's cache, and the discovery list.
public struct ScoredEpisode: Identifiable, Sendable, Hashable {
  public var id: MediaGUID { episode.mediaGUID }
  public let feedURL: FeedURL
  public let episode: UnsavedPodcastEpisode
  public let score: Float
}
