// Copyright Justin Bishop, 2026

import Foundation
public import GRDB
public import Tagged

// Narrow projection of `Episode` carrying only the text embeddings hash and
// embed, so embedding hydration skips transcripts and other payload columns.
public struct EmbeddingSourceEpisode: FetchableRecord, Identifiable, Sendable, TableRecord {
  public static let databaseTableName: String = Episode.databaseTableName
  public static var databaseSelection: [any SQLSelectable] {
    [
      Episode.Columns.id,
      Episode.Columns.podcastId,
      Episode.Columns.title,
      Episode.Columns.description,
    ]
  }

  public let id: Episode.ID
  public let podcastID: Podcast.ID
  public let title: String
  public let description: String?

  public init(_ episode: Episode) {
    id = episode.id
    podcastID = episode.podcastID
    title = episode.title
    description = episode.description
  }

  public init(row: Row) throws {
    id = row[Episode.Columns.id]
    podcastID = row[Episode.Columns.podcastId]
    title = row[Episode.Columns.title]
    description = row[Episode.Columns.description]
  }

  public var toString: String { "[\(id)] - \(title)" }
}
