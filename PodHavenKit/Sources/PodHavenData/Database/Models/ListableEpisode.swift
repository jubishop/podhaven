// Copyright Justin Bishop, 2026

public import CoreMedia
public import Foundation
public import GRDB
public import Tagged

// Slim list-row shape rooted in the Episode table — the Episode-side
// projection of `ListablePodcastEpisode` minus the joined Podcast columns.
// Both list types share `databaseSelection` and `init(row:)` from here so
// the Episode-side column list, correlated tag-IDs subquery, and row decode
// live in exactly one place. Callers that already hold the parent `Podcast`
// (e.g. `PodcastSeriesDetail`) fold it in at the view-model layer instead
// of re-emitting podcast columns per row from SQLite.
public struct ListableEpisode:
  EpisodeFoundational,
  FetchableRecord,
  Hashable,
  Identifiable,
  Sendable,
  TableRecord
{
  public static let databaseTableName: String = Episode.databaseTableName
  public static var databaseSelection: [any SQLSelectable] {
    observedSelection + [Episode.Columns.currentTime]
  }

  // Every selected column except playback progress: observations track this,
  // so playback checkpoints don't wake them.
  public static var observedSelection: [any SQLSelectable] {
    [
      Episode.Columns.id,
      Episode.Columns.guid,
      Episode.Columns.mediaURL,
      Episode.Columns.title,
      Episode.Columns.pubDate,
      Episode.Columns.duration,
      Episode.Columns.image,
      Episode.Columns.finishDate,
      Episode.Columns.queueOrder,
      Episode.Columns.saveInCache,
      Episode.Columns.cachedFilename,
      Episode.Columns.downloading,
      Episode.Columns.creationDate,
      Episode.Columns.queueDate,
      Episode.Columns.rating,
      EpisodeTag.tagIDsSelectable,
      EpisodeEmbedding.existsSelectable,
      Episode.hasTranscriptSelectable,
    ]
  }

  // MARK: - Episode Fields

  public let id: Episode.ID
  public var episodeID: Episode.ID? { id }
  public let guid: GUID
  public let mediaURL: MediaURL
  public let title: String
  public let pubDate: Date
  public let duration: CMTime
  public let episodeImage: URL?
  public let finishDate: Date?
  public let currentTime: CMTime
  public let queueOrder: Int?
  public let cacheStatus: Episode.CacheStatus
  public let saveInCache: Bool
  public let creationDate: Date
  public let queueDate: Date?
  public let rating: EpisodeRating?
  public let tagIDs: Set<Tag.ID>
  public let hasEmbedding: Bool
  public let hasTranscript: Bool

  // MARK: - EpisodeFoundational

  public var mediaGUID: MediaGUID { MediaGUID(guid: guid, mediaURL: mediaURL) }

  // MARK: - FetchableRecord

  public init(row: Row) throws {
    id = row[Episode.Columns.id]
    guid = row[Episode.Columns.guid]
    mediaURL = row[Episode.Columns.mediaURL]
    title = row[Episode.Columns.title]
    pubDate = row[Episode.Columns.pubDate]
    duration = row[Episode.Columns.duration]
    episodeImage = row[Episode.Columns.image]
    finishDate = row[Episode.Columns.finishDate]
    currentTime = row[Episode.Columns.currentTime]
    queueOrder = row[Episode.Columns.queueOrder]
    saveInCache = row[Episode.Columns.saveInCache]
    creationDate = row[Episode.Columns.creationDate]
    queueDate = row[Episode.Columns.queueDate]
    rating = row[Episode.Columns.rating]
    hasEmbedding = row[EpisodeEmbedding.existsColumnName]
    hasTranscript = row[Episode.hasTranscriptColumnName]

    tagIDs = try EpisodeTag.decodeTagIDs(from: row)

    cacheStatus = .from(
      cachedFilename: row[Episode.Columns.cachedFilename] as String?,
      downloading: row[Episode.Columns.downloading] as Bool
    )
  }

  // MARK: - In-Memory Projection

  public init(from episode: Episode, tagIDs: Set<Tag.ID> = [], hasEmbedding: Bool = false) {
    self.id = episode.id
    self.guid = episode.guid
    self.mediaURL = episode.mediaURL
    self.title = episode.title
    self.pubDate = episode.pubDate
    self.duration = episode.duration
    self.episodeImage = episode.image
    self.finishDate = episode.finishDate
    self.currentTime = episode.currentTime
    self.queueOrder = episode.queueOrder
    self.saveInCache = episode.saveInCache
    self.creationDate = episode.creationDate
    self.queueDate = episode.queueDate
    self.rating = episode.rating
    self.tagIDs = tagIDs
    self.cacheStatus = episode.cacheStatus
    self.hasEmbedding = hasEmbedding
    self.hasTranscript = episode.hasTranscript
  }
}
