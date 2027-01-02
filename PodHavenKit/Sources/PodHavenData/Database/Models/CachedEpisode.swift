// Copyright Justin Bishop, 2026

public import Foundation
public import GRDB
public import Tagged

// Narrow projection of `Episode` carrying only what cache purging and podcast
// deletion read, so they skip transcripts and other payload columns.
public struct CachedEpisode: FetchableRecord, Identifiable, Sendable, TableRecord {
  public static let databaseTableName: String = Episode.databaseTableName
  public static var databaseSelection: [any SQLSelectable] {
    [
      Episode.Columns.id,
      Episode.Columns.title,
      Episode.Columns.cachedFilename,
      Episode.Columns.queueOrder,
      Episode.Columns.saveInCache,
      Episode.Columns.finishDate,
    ]
  }

  public let id: Episode.ID
  public let title: String
  private let cachedFilename: String?
  private let queueOrder: Int?
  public let saveInCache: Bool
  public let finishDate: Date?

  public init(row: Row) throws {
    id = row[Episode.Columns.id]
    title = row[Episode.Columns.title]
    cachedFilename = row[Episode.Columns.cachedFilename]
    queueOrder = row[Episode.Columns.queueOrder]
    saveInCache = row[Episode.Columns.saveInCache]
    finishDate = row[Episode.Columns.finishDate]
  }

  public var cachedURL: CachedURL? {
    guard let cachedFilename else { return nil }
    return CachedURL(filename: cachedFilename)
  }

  public var queued: Bool { queueOrder != nil }
  public var finished: Bool { finishDate != nil }
  public var toString: String { "[\(id)] - \(title)" }
}
