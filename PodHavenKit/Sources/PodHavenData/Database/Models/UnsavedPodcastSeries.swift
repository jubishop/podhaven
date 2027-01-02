// Copyright Justin Bishop, 2025

import Foundation
import GRDB
public import IdentifiedCollections
public import Tagged

public struct UnsavedPodcastSeries: Equatable, Hashable, Identifiable, Sendable, Stringable {
  public var id: FeedURL { unsavedPodcast.id }

  public let unsavedPodcast: UnsavedPodcast
  public let unsavedEpisodes: IdentifiedArrayOf<UnsavedEpisode>

  public init(unsavedPodcast: UnsavedPodcast, unsavedEpisodes: [UnsavedEpisode] = []) {
    self.init(
      unsavedPodcast: unsavedPodcast,
      unsavedEpisodes: IdentifiedArrayOf(uniqueElements: unsavedEpisodes)
    )
  }

  public init(unsavedPodcast: UnsavedPodcast, unsavedEpisodes: IdentifiedArrayOf<UnsavedEpisode>) {
    self.unsavedPodcast = unsavedPodcast
    self.unsavedEpisodes = unsavedEpisodes
  }

  // MARK: - Stringable

  public var toString: String { unsavedPodcast.toString }
}
