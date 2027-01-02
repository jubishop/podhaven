// Copyright Justin Bishop, 2026

public import Foundation
public import GRDB
import SavedMacro
public import Tagged

public struct UnsavedEpisodeEmbedding:
  Equatable,
  Identifiable,
  Savable,
  VectorStorable
{
  public var id: Episode.ID { episodeId }

  // MARK: - Data

  public static let databaseTableName: String = "episodeEmbedding"

  public let episodeId: Episode.ID
  public let vector: Data
  public let sourceHash: String
  public let embeddingRevision: Int
  public let recipeVersion: Int
  public let dimension: Int
  public let verificationDate: Date

  public init(
    episodeId: Episode.ID,
    vector: Data,
    sourceHash: String,
    embeddingRevision: Int,
    recipeVersion: Int,
    dimension: Int,
    verificationDate: Date
  ) {
    self.episodeId = episodeId
    self.vector = vector
    self.sourceHash = sourceHash
    self.embeddingRevision = embeddingRevision
    self.recipeVersion = recipeVersion
    self.dimension = dimension
    self.verificationDate = verificationDate
  }

  // MARK: - Stringable / Searchable

  public var toString: String { "embedding[\(episodeId)]" }
  public var searchableString: String { toString }
}

@Saved<UnsavedEpisodeEmbedding>
public struct EpisodeEmbedding: Equatable, Saved, VectorStorable {
  // MARK: - Associations

  public static let episode = belongsTo(Episode.self)

  // MARK: - Columns

  public enum Columns {
    public static let id = Column("id")
    public static let episodeId = Column("episodeId")
    public static let vector = Column("vector")
    public static let sourceHash = Column("sourceHash")
    public static let embeddingRevision = Column("embeddingRevision")
    public static let recipeVersion = Column("recipeVersion")
    public static let dimension = Column("dimension")
    public static let creationDate = Column("creationDate")
    public static let verificationDate = Column("verificationDate")
  }

  // MARK: - Passthroughs

  public var episodeId: Episode.ID { unsaved.episodeId }
  public var vector: Data { unsaved.vector }
  public var sourceHash: String { unsaved.sourceHash }
  public var embeddingRevision: Int { unsaved.embeddingRevision }
  public var dimension: Int { unsaved.dimension }
  public var verificationDate: Date { unsaved.verificationDate }

  // MARK: - Correlated Existence Selection

  // The column-name string for the existence flag we expose on an Episode
  // row via `existsSelectable`. Shared so callers (selectable + row decoders)
  // never disagree on the alias.
  static let existsColumnName: String = "hasEmbedding"
  static var existsSelectable: any SQLSelectable {
    Episode.hasEmbedding.forKey(existsColumnName)
  }
}
