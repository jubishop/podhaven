// Copyright Justin Bishop, 2026

import Foundation
import GRDB
import Tagged

// Narrow projection of `Episode` carrying only what cache purging and podcast
// deletion read, so they skip transcripts and other payload columns.
struct CachedEpisode: FetchableRecord, Identifiable, Sendable, TableRecord {
  static let databaseTableName: String = Episode.databaseTableName
  static var databaseSelection: [any SQLSelectable] {
    [
      Episode.Columns.id,
      Episode.Columns.title,
      Episode.Columns.cachedFilename,
      Episode.Columns.queueOrder,
      Episode.Columns.saveInCache,
      Episode.Columns.finishDate,
    ]
  }

  let id: Episode.ID
  let title: String
  private let cachedFilename: String?
  private let queueOrder: Int?
  let saveInCache: Bool
  let finishDate: Date?

  init(row: Row) throws {
    id = row[Episode.Columns.id]
    title = row[Episode.Columns.title]
    cachedFilename = row[Episode.Columns.cachedFilename]
    queueOrder = row[Episode.Columns.queueOrder]
    saveInCache = row[Episode.Columns.saveInCache]
    finishDate = row[Episode.Columns.finishDate]
  }

  var cachedURL: CachedURL? {
    guard let cachedFilename else { return nil }
    return CacheManager.resolveCachedFilepath(for: cachedFilename)
  }

  var queued: Bool { queueOrder != nil }
  var finished: Bool { finishDate != nil }
  var toString: String { "[\(id)] - \(title)" }
}
