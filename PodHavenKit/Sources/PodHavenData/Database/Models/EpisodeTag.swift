// Copyright Justin Bishop, 2026

import Foundation
public import GRDB

public struct EpisodeTag:
  Codable,
  Equatable,
  FetchableRecord,
  Hashable,
  PersistableRecord,
  Sendable,
  TableRecord,
  TagJoinableTable
{
  // MARK: - Data

  public static let databaseTableName: String = "episodeTag"

  public let episodeId: Episode.ID
  public let tagId: Tag.ID

  public init(episodeId: Episode.ID, tagId: Tag.ID) {
    self.episodeId = episodeId
    self.tagId = tagId
  }

  // MARK: - Associations

  public static let episode = belongsTo(Episode.self)
  public static let tag = belongsTo(Tag.self)

  // MARK: - Columns

  public enum Columns {
    public static let episodeId = Column("episodeId")
    public static let tagId = Column("tagId")
  }

  // MARK: - TagJoinableTable

  public static let parentTableName = Episode.databaseTableName
  public static let parentIdColumnName = Columns.episodeId.name
}
