// Copyright Justin Bishop, 2026

import Foundation
public import GRDB
public import IdentifiedCollections
public import Tagged

// Detail-view shape returned by `Repo.podcastSeriesDetail(...)` and
// `Observatory.podcastSeriesDetail(...)`. Carries:
//   * the parent `Podcast`
//   * a list of `ListableEpisode`s — the slim episode-row shape with tag
//     IDs materialised, *without* the joined Podcast columns the parent
//     already has
//   * the podcast's own tags (empty when none assigned)
// Distinct from `PodcastSeries`, which keeps full `Episode` rows for callers
// that need the complete saved shape.
public struct PodcastSeriesDetail: Equatable, Hashable, Identifiable, Sendable, Stringable {
  public var id: Podcast.ID { podcast.id }

  public let podcast: Podcast
  public let episodes: IdentifiedArrayOf<ListableEpisode>
  public let tags: IdentifiedArrayOf<Tag>

  public init(
    podcast: Podcast,
    episodes: IdentifiedArrayOf<ListableEpisode> = [],
    tags: IdentifiedArrayOf<Tag> = []
  ) {
    self.podcast = podcast
    self.episodes = episodes
    self.tags = tags
  }

  // MARK: - Fetch

  // Single source of truth for the three-query detail fetch — used by
  // both `Repo.podcastSeriesDetail(_:)` (one-shot read) and
  // `Observatory.podcastSeriesDetail(_:)` (live ValueObservation).
  // The observation tracks `observedRegions`, which mirror these queries.
  public static func fetchOne(_ podcastID: Podcast.ID, in db: Database) throws
    -> PodcastSeriesDetail?
  {
    guard let podcast = try Podcast.withID(podcastID).fetchOne(db) else { return nil }
    return try fetchOne(podcast: podcast, in: db)
  }

  public static func fetchOne(podcast: Podcast, in db: Database) throws -> PodcastSeriesDetail {
    let episodes = try episodesRequest(podcast.id).fetchAll(db)
    let tags = try tagsRequest(podcast.id).fetchAll(db)
    return PodcastSeriesDetail(
      podcast: podcast,
      episodes: IdentifiedArrayOf(uniqueElements: episodes),
      tags: IdentifiedArrayOf(uniqueElements: tags)
    )
  }

  // What `fetchOne` reads, minus episode playback progress.
  public static func observedRegions(_ podcastID: Podcast.ID) -> [any DatabaseRegionConvertible] {
    [
      Podcast.withID(podcastID),
      episodesRequest(podcastID).select(ListableEpisode.observedSelection),
      tagsRequest(podcastID),
    ]
  }

  private static func episodesRequest(_ podcastID: Podcast.ID)
    -> QueryInterfaceRequest<ListableEpisode>
  {
    ListableEpisode
      .filter(Episode.Columns.podcastId == podcastID)
      .order(Episode.Columns.pubDate.desc)
  }

  private static func tagsRequest(_ podcastID: Podcast.ID) -> QueryInterfaceRequest<Tag> {
    Tag
      .joining(required: Tag.podcastTags.filter(PodcastTag.Columns.podcastId == podcastID))
      .orderedByName()
  }

  // MARK: - Stringable

  public var toString: String { podcast.toString }
}
