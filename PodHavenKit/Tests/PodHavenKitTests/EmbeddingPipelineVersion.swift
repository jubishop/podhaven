// Copyright Justin Bishop, 2027

import PodHavenData

extension EmbeddingPipelineVersion {
  // Stands in for the app's recipe, which the repositories only compare.
  static let currentRecipe = 7

  init(embeddingRevision: Int) {
    self.init(embeddingRevision: embeddingRevision, recipeVersion: Self.currentRecipe)
  }
}
