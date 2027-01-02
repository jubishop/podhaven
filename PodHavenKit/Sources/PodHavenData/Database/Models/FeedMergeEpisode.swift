// Copyright Justin Bishop, 2026

public import CoreMedia
public import Foundation
public import GRDB
public import Tagged

public struct FeedMergeEpisode: FetchableRecord, Identifiable, RSSUpdatable, Sendable, TableRecord {
  public static let databaseTableName: String = Episode.databaseTableName
  public static var databaseSelection: [any SQLSelectable] {
    [
      Episode.Columns.id,
      Episode.Columns.guid,
      Episode.Columns.mediaURL,
      Episode.Columns.title,
      Episode.Columns.pubDate,
      Episode.Columns.duration,
      Episode.Columns.description,
      Episode.Columns.link,
      Episode.Columns.image,
      Episode.Columns.publisherTranscriptReferencesJSON,
    ]
  }

  public let id: Episode.ID
  public var guid: GUID
  public let mediaURL: MediaURL
  public let title: String
  public let pubDate: Date
  public let duration: CMTime
  public let description: String?
  public let link: URL?
  public let image: URL?
  public let publisherTranscriptReferencesJSON: String?

  public init(id: Episode.ID, from episode: UnsavedEpisode) {
    self.id = id
    self.guid = episode.guid
    self.mediaURL = episode.mediaURL
    self.title = episode.title
    self.pubDate = episode.pubDate
    self.duration = episode.duration
    self.description = episode.description
    self.link = episode.link
    self.image = episode.image
    self.publisherTranscriptReferencesJSON = episode.publisherTranscriptReferencesJSONValue
  }

  public init(row: Row) throws {
    id = row[Episode.Columns.id]
    guid = row[Episode.Columns.guid]
    mediaURL = row[Episode.Columns.mediaURL]
    title = row[Episode.Columns.title]
    pubDate = row[Episode.Columns.pubDate]
    duration = row[Episode.Columns.duration]
    description = row[Episode.Columns.description]
    link = row[Episode.Columns.link]
    image = row[Episode.Columns.image]
    publisherTranscriptReferencesJSON = row[Episode.Columns.publisherTranscriptReferencesJSON]
  }

  public var rssUpdatableColumns: [(any ColumnExpression, any SQLExpressible)] {
    [
      (Episode.Columns.guid, guid),
      (Episode.Columns.mediaURL, mediaURL),
      (Episode.Columns.title, title),
      (Episode.Columns.pubDate, pubDate),
      (Episode.Columns.description, description),
      (Episode.Columns.link, link),
      (Episode.Columns.image, image),
      (Episode.Columns.publisherTranscriptReferencesJSON, publisherTranscriptReferencesJSON),
    ]
  }

  public func rssEquals(_ other: FeedMergeEpisode) -> Bool {
    guid == other.guid
      && mediaURL == other.mediaURL
      && title == other.title
      && pubDate == other.pubDate
      && description == other.description
      && link == other.link
      && image == other.image
      && publisherTranscriptReferencesJSON == other.publisherTranscriptReferencesJSON
  }
}
