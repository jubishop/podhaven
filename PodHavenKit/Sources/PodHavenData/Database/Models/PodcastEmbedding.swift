// Copyright Justin Bishop, 2026

public import Foundation
public import GRDB
import SavedMacro
public import Tagged

public struct UnsavedPodcastEmbedding:
  Identifiable,
  Savable,
  VectorStorable
{
  public var id: Podcast.ID { podcastId }

  // MARK: - Data

  public static let databaseTableName: String = "podcastEmbedding"

  public let podcastId: Podcast.ID
  public let vector: Data
  public let sourceHash: String
  public let embeddingRevision: Int
  public let dimension: Int

  public init(
    podcastId: Podcast.ID,
    vector: Data,
    sourceHash: String,
    embeddingRevision: Int,
    dimension: Int
  ) {
    self.podcastId = podcastId
    self.vector = vector
    self.sourceHash = sourceHash
    self.embeddingRevision = embeddingRevision
    self.dimension = dimension
  }

  // MARK: - Stringable / Searchable

  public var toString: String { "embedding[\(podcastId)]" }
  public var searchableString: String { toString }
}

@Saved<UnsavedPodcastEmbedding>
public struct PodcastEmbedding: Saved, VectorStorable {
  // MARK: - Associations

  public static let podcast = belongsTo(Podcast.self)

  // MARK: - Columns

  public enum Columns {
    public static let id = Column("id")
    public static let podcastId = Column("podcastId")
    public static let vector = Column("vector")
    public static let sourceHash = Column("sourceHash")
    public static let embeddingRevision = Column("embeddingRevision")
    public static let dimension = Column("dimension")
    public static let creationDate = Column("creationDate")
  }

  // MARK: - Passthroughs

  public var podcastId: Podcast.ID { unsaved.podcastId }
  public var vector: Data { unsaved.vector }
  public var sourceHash: String { unsaved.sourceHash }
  public var embeddingRevision: Int { unsaved.embeddingRevision }
  public var dimension: Int { unsaved.dimension }
}
