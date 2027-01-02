// Copyright Justin Bishop, 2026

public struct EmbeddingPipelineVersion: Codable, Equatable, Sendable {
  public let embeddingRevision: Int
  public let recipeVersion: Int

  package init(embeddingRevision: Int, recipeVersion: Int) {
    self.embeddingRevision = embeddingRevision
    self.recipeVersion = recipeVersion
  }

  public init(embeddingRevision: Int) {
    self.init(embeddingRevision: embeddingRevision, recipeVersion: EmbeddingService.recipeVersion)
  }
}
