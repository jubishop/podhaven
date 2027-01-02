// Copyright Justin Bishop, 2025

import Foundation
public import GRDB
public import IdentifiedCollections
public import Tagged

// Full saved-series shape for callers that genuinely need every `Episode`
// row. Detail-view callers should use `PodcastSeriesDetail` instead — it
// carries tag IDs and the slim listable-episode shape.
public struct PodcastSeries: Decodable, Equatable, FetchableRecord, Hashable, Identifiable,
  Sendable, Stringable
{
  public var id: Podcast.ID { podcast.id }

  public let podcast: Podcast
  public let episodes: IdentifiedArrayOf<Episode>

  public init(
    podcast: Podcast,
    episodes: [Episode] = []
  ) {
    self.init(
      podcast: podcast,
      episodes: IdentifiedArrayOf(uniqueElements: episodes)
    )
  }

  public init(
    podcast: Podcast,
    episodes: IdentifiedArrayOf<Episode>
  ) {
    self.podcast = podcast
    self.episodes = episodes
  }

  // MARK: - Decodable

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    podcast = try container.decode(Podcast.self, forKey: .podcast)
    episodes = IdentifiedArrayOf(
      uniqueElements: try container.decode([Episode].self, forKey: .episodes)
    )
  }

  private enum CodingKeys: String, CodingKey {
    case podcast
    case episodes
  }

  // MARK: - Stringable

  public var toString: String { podcast.toString }

  // MARK: - Detail Projection

  public func toDetail(tags: IdentifiedArrayOf<Tag> = []) -> PodcastSeriesDetail {
    PodcastSeriesDetail(
      podcast: podcast,
      episodes: IdentifiedArrayOf(uniqueElements: episodes.map { ListableEpisode(from: $0) }),
      tags: tags
    )
  }
}
