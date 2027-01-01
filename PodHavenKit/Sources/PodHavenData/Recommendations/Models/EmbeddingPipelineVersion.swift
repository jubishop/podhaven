// Copyright Justin Bishop, 2026

public struct EmbeddingPipelineVersion: Codable, Equatable, Sendable {
  public let embeddingRevision: Int
  public let recipeVersion: Int

  public init(embeddingRevision: Int, recipeVersion: Int) {
    self.embeddingRevision = embeddingRevision
    self.recipeVersion = recipeVersion
  }
}
