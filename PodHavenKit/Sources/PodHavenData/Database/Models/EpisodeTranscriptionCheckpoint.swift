// Copyright Justin Bishop, 2026

import Foundation
public import GRDB

public struct EpisodeTranscriptionCheckpoint:
  Codable,
  FetchableRecord,
  PersistableRecord,
  Sendable,
  TableRecord
{
  public static let databaseTableName = "episodeTranscriptionCheckpoint"

  public let episodeId: Episode.ID
  public let checkpointJSON: String

  public static let episode = belongsTo(Episode.self)

  public enum Columns {
    public static let episodeId = Column("episodeId")
    public static let checkpointJSON = Column("checkpointJSON")
  }

  public init(episodeId: Episode.ID, checkpoint: TranscriptionCheckpoint) throws {
    self.episodeId = episodeId
    self.checkpointJSON = try checkpoint.jsonString()
  }

  public func checkpoint() throws -> TranscriptionCheckpoint {
    try TranscriptionCheckpoint(decoding: checkpointJSON)
  }
}
