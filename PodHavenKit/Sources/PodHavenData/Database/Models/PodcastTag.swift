// Copyright Justin Bishop, 2026

import Foundation
public import GRDB

public struct PodcastTag:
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

  public static let databaseTableName: String = "podcastTag"

  public let podcastId: Podcast.ID
  public let tagId: Tag.ID

  public init(podcastId: Podcast.ID, tagId: Tag.ID) {
    self.podcastId = podcastId
    self.tagId = tagId
  }

  // MARK: - Associations

  public static let podcast = belongsTo(Podcast.self)
  public static let tag = belongsTo(Tag.self)

  // MARK: - Columns

  public enum Columns {
    public static let podcastId = Column("podcastId")
    public static let tagId = Column("tagId")
  }

  // MARK: - TagJoinableTable

  public static let parentTableName = Podcast.databaseTableName
  public static let parentIdColumnName = Columns.podcastId.name
}
