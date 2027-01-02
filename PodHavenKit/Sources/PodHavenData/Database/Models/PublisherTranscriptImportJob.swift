// Copyright Justin Bishop, 2026

public import Foundation
public import GRDB

public struct PublisherTranscriptImportJob:
  Codable,
  FetchableRecord,
  PersistableRecord,
  Sendable,
  TableRecord
{
  public static let databaseTableName = "publisherTranscriptImportJob"

  public let episodeId: Episode.ID
  public let attemptCount: Int
  public let nextAttemptAt: Date

  public enum Columns {
    public static let episodeId = Column("episodeId")
    public static let attemptCount = Column("attemptCount")
    public static let nextAttemptAt = Column("nextAttemptAt")
  }

  public init(
    episodeId: Episode.ID,
    attemptCount: Int = 0,
    nextAttemptAt: Date
  ) {
    self.episodeId = episodeId
    self.attemptCount = attemptCount
    self.nextAttemptAt = nextAttemptAt
  }
}
