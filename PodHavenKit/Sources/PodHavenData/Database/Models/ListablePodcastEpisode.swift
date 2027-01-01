// Copyright Justin Bishop, 2026

public import CoreMedia
public import Foundation
public import GRDB
import PodHavenKit
public import Tagged

public struct ListablePodcastEpisode:
  EpisodeListable,
  FetchableRecord,
  Hashable,
  Identifiable,
  Searchable,
  Sendable,
  TableRecord
{
  public static let databaseTableName: String = Episode.databaseTableName
  public static var databaseSelection: [any SQLSelectable] { ListableEpisode.databaseSelection }

  // MARK: - Associations

  public static let podcast = belongsTo(Podcast.self)

  // MARK: - Stored Fields

  let core: ListableEpisode
  public let feedURL: FeedURL
  public let podcastImage: URL
  public let podcastTitle: String

  // MARK: - Identifiable

  public var id: Episode.ID { core.id }

  // MARK: - Forwarded Episode Fields

  public var episodeID: Episode.ID? { id }
  public var mediaGUID: MediaGUID { core.mediaGUID }
  public var title: String { core.title }
  public var pubDate: Date { core.pubDate }
  public var duration: CMTime { core.duration }
  public var queueOrder: Int? { core.queueOrder }
  public var cacheStatus: Episode.CacheStatus { core.cacheStatus }
  public var saveInCache: Bool { core.saveInCache }
  public var hasTranscript: Bool { core.hasTranscript }
  public var currentTime: CMTime { core.currentTime }
  public var finishDate: Date? { core.finishDate }
  public var rating: EpisodeRating? { core.rating }
  public var tagIDs: Set<Tag.ID> { core.tagIDs }
  public var episodeImage: URL? { core.episodeImage }
  public var creationDate: Date { core.creationDate }
  public var queueDate: Date? { core.queueDate }
  public var hasEmbedding: Bool { core.hasEmbedding }

  // MARK: - EpisodeListable

  public var image: URL { core.episodeImage ?? podcastImage }

  // MARK: - Searchable

  public var searchableString: String { "\(core.title) - \(podcastTitle)" }

  // MARK: - In-Memory Construction

  // Used by `PodcastDetailViewModel` to fold the parent `Podcast` it already
  // holds together with the slim DB-fetched `ListableEpisode` row.
  public init(podcast: Podcast, episode: ListableEpisode) {
    core = episode
    feedURL = podcast.feedURL
    podcastImage = podcast.image
    podcastTitle = podcast.title
  }

  // MARK: - FetchableRecord

  public init(row: Row) throws {
    core = try ListableEpisode(row: row)
    guard let podcastRow = row.scopes["podcast"] else {
      Assert.fatal("ListablePodcastEpisode requires podcast scope via including(required:)")
    }
    feedURL = podcastRow[Podcast.Columns.feedURL]
    podcastImage = podcastRow[Podcast.Columns.image]
    podcastTitle = podcastRow[Podcast.Columns.title]
  }

  // MARK: - Joined Podcast Column Selection

  // Columns we read from the joined Podcast row. These can't sit in
  // `databaseSelection` because that controls the *primary* table's columns;
  // the join is narrowed via `Episode.podcast.select(podcastColumns)` below.
  static var podcastColumns: [any SQLSelectable] {
    [
      Podcast.Columns.feedURL,
      Podcast.Columns.image,
      Podcast.Columns.title,
    ]
  }

  public static func request(
    filter: SQLExpression,
    order: SQLOrdering? = Episode.Columns.pubDate.desc,
    limit: Int = Int.max
  ) -> QueryInterfaceRequest<ListablePodcastEpisode> {
    var request =
      ListablePodcastEpisode
      .filter(filter)
      .including(required: ListablePodcastEpisode.podcast.select(podcastColumns))
    if let order { request = request.order(order, Episode.Columns.id.asc) }
    return request.limit(limit)
  }
}
