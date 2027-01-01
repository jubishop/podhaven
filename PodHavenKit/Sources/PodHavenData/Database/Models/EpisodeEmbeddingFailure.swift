// Copyright Justin Bishop, 2026

public import GRDB

public struct EpisodeEmbeddingFailure:
  Codable,
  Equatable,
  FetchableRecord,
  PersistableRecord,
  Sendable,
  TableRecord
{
  public static let databaseTableName = "episodeEmbeddingFailure"

  public let episodeId: Episode.ID
  public let episodeContentUpdatedAt: String
  public let podcastContentUpdatedAt: String
  public let embeddingRevision: Int
  public let recipeVersion: Int
  public let attemptCount: Int

  public init(
    episodeId: Episode.ID,
    episodeContentUpdatedAt: String,
    podcastContentUpdatedAt: String,
    embeddingRevision: Int,
    recipeVersion: Int,
    attemptCount: Int
  ) {
    self.episodeId = episodeId
    self.episodeContentUpdatedAt = episodeContentUpdatedAt
    self.podcastContentUpdatedAt = podcastContentUpdatedAt
    self.embeddingRevision = embeddingRevision
    self.recipeVersion = recipeVersion
    self.attemptCount = attemptCount
  }

  public static let episode = belongsTo(Episode.self)

  public enum Columns {
    public static let episodeId = Column("episodeId")
    public static let episodeContentUpdatedAt = Column("episodeContentUpdatedAt")
    public static let podcastContentUpdatedAt = Column("podcastContentUpdatedAt")
    public static let embeddingRevision = Column("embeddingRevision")
    public static let recipeVersion = Column("recipeVersion")
    public static let attemptCount = Column("attemptCount")
  }
}
