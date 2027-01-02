// Copyright Justin Bishop, 2026

public import GRDB

public enum TranscriptionWorkMode:
  String,
  Codable,
  DatabaseValueConvertible,
  Hashable,
  Sendable
{
  case publisherPreferred
  case onDeviceReplacement
}

public struct TranscriptionWork: Equatable, Hashable, Sendable {
  public let episodeID: Episode.ID
  public let mode: TranscriptionWorkMode

  public init(episodeID: Episode.ID, mode: TranscriptionWorkMode) {
    self.episodeID = episodeID
    self.mode = mode
  }
}

public enum PublisherTranscriptReplacementResult: Sendable {
  case replaced
  case publisherTranscriptUnavailable
  case workModeChanged
}

public struct EpisodeTranscriptionQueueEntry:
  Codable,
  FetchableRecord,
  PersistableRecord,
  Sendable,
  TableRecord
{
  public static let databaseTableName = "episodeTranscriptionQueue"

  public let position: Int64?
  public let episodeId: Episode.ID
  public let workMode: TranscriptionWorkMode

  public enum Columns {
    public static let position = Column("position")
    public static let episodeId = Column("episodeId")
    public static let workMode = Column("workMode")
  }

  public init(
    episodeId: Episode.ID,
    workMode: TranscriptionWorkMode = .publisherPreferred
  ) {
    position = nil
    self.episodeId = episodeId
    self.workMode = workMode
  }

  public var work: TranscriptionWork {
    TranscriptionWork(episodeID: episodeId, mode: workMode)
  }
}
