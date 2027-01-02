// Copyright Justin Bishop, 2025

public import Foundation
public import GRDB
public import Tagged

@dynamicMemberLookup
public struct PodcastWithEpisodeMetadata<PodcastType: PodcastListable>: Searchable, Stringable {
  // MARK: - Getters

  public subscript<T>(dynamicMember keyPath: KeyPath<PodcastType, T>) -> T {
    podcast[keyPath: keyPath]
  }

  // MARK: - Identifiable

  public var id: PodcastType.ID { podcast.id }

  // MARK: - Stringable / Searchable

  public var toString: String { podcast.toString }
  public var searchableString: String { podcast.searchableString }

  // MARK: - Data

  public let podcast: PodcastType
  public let episodeCount: Int
  public let mostRecentEpisodeDate: Date?
  public let tagIDs: Set<Tag.ID>

  // Resolved cadence for saved podcasts, mirroring the PodcastsView freshness
  // bucket: manual override else cached inference. `nil` means no freshness
  // bucket, so metadata UI falls back to the plain date icon.
  public let resolvedFreshnessCadence: FreshnessCadence?

  // MARK: - Initialization

  public init(
    podcast: PodcastType,
    episodeCount: Int,
    mostRecentEpisodeDate: Date?,
    tagIDs: Set<Tag.ID> = [],
    resolvedFreshnessCadence: FreshnessCadence? = nil
  ) {
    self.podcast = podcast
    self.episodeCount = episodeCount
    self.mostRecentEpisodeDate = mostRecentEpisodeDate
    self.tagIDs = tagIDs
    self.resolvedFreshnessCadence = resolvedFreshnessCadence
  }
}

// MARK: - FetchableRecord

extension PodcastWithEpisodeMetadata: FetchableRecord
where PodcastType: FetchableRecord & TableRecord {
  public init(row: Row) throws {
    self.podcast = try PodcastType(row: row)
    self.episodeCount = row[CodingKeys.episodeCount]
    self.mostRecentEpisodeDate = row[CodingKeys.mostRecentEpisodeDate]
    self.tagIDs = try PodcastTag.decodeTagIDs(from: row)
    let manual: FreshnessCadence? = row[Podcast.Columns.freshnessCadence]
    let inferred: FreshnessCadence? = row[Podcast.Columns.inferredFreshnessCadence]
    self.resolvedFreshnessCadence = manual ?? inferred
  }

  public enum CodingKeys: String, CodingKey, ColumnExpression {
    case episodeCount
    case mostRecentEpisodeDate
  }

  // MARK: Query Builders

  public static func all(
    _ filter: PodcastFilter = { $0 }
  ) -> QueryInterfaceRequest<PodcastWithEpisodeMetadata> {
    let selection =
      PodcastType.databaseSelection + [
        Podcast.Columns.freshnessCadence,
        Podcast.Columns.inferredFreshnessCadence,
        PodcastTag.tagIDsSelectable,
      ]
    return filter(Podcast.all().select(selection))
      .annotated(with: [
        Podcast.episodes.count.forKey(CodingKeys.episodeCount),
        Podcast.episodes.max(\.pubDate).forKey(CodingKeys.mostRecentEpisodeDate),
      ])
      .asRequest(of: PodcastWithEpisodeMetadata.self)
  }
}
