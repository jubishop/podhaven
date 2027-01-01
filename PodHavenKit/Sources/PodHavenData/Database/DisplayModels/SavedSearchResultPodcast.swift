// Copyright Justin Bishop, 2026

public import Foundation

public struct SavedSearchResultPodcast: Hashable, Sendable {
  public let resultFeedURL: FeedURL
  public let originalPodcast: UnsavedPodcast
  public let originalEpisodeCount: Int
  public let originalMostRecentEpisodeDate: Date?
  public let savedPodcast: ListablePodcast

  public init(
    resultFeedURL: FeedURL,
    originalPodcast: UnsavedPodcast,
    originalEpisodeCount: Int,
    originalMostRecentEpisodeDate: Date?,
    savedPodcast: ListablePodcast
  ) {
    self.resultFeedURL = resultFeedURL
    self.originalPodcast = originalPodcast
    self.originalEpisodeCount = originalEpisodeCount
    self.originalMostRecentEpisodeDate = originalMostRecentEpisodeDate
    self.savedPodcast = savedPodcast
  }

  // Hash/equality on the canonical podcast (not resultFeedURL) so SwiftUI
  // diffs by content, not by which search slot the row occupies.
  public func hash(into hasher: inout Hasher) {
    hasher.combine(savedPodcast)
  }

  public static func == (lhs: SavedSearchResultPodcast, rhs: SavedSearchResultPodcast) -> Bool {
    lhs.savedPodcast == rhs.savedPodcast
  }
}
