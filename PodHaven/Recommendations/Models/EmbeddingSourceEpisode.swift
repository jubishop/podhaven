// Copyright Justin Bishop, 2026

import Foundation
import GRDB
import Tagged

// Narrow projection of `Episode` carrying only the text embeddings hash and
// embed, so embedding hydration skips transcripts and other payload columns.
struct EmbeddingSourceEpisode: FetchableRecord, Identifiable, Sendable, TableRecord {
  static let databaseTableName: String = Episode.databaseTableName
  static var databaseSelection: [any SQLSelectable] {
    [
      Episode.Columns.id,
      Episode.Columns.podcastId,
      Episode.Columns.title,
      Episode.Columns.description,
    ]
  }

  let id: Episode.ID
  let podcastID: Podcast.ID
  let title: String
  let description: String?

  init(_ episode: Episode) {
    id = episode.id
    podcastID = episode.podcastID
    title = episode.title
    description = episode.description
  }

  init(row: Row) throws {
    id = row[Episode.Columns.id]
    podcastID = row[Episode.Columns.podcastId]
    title = row[Episode.Columns.title]
    description = row[Episode.Columns.description]
  }

  var toString: String { "[\(id)] - \(title)" }
}
