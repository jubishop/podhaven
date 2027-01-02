// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData

struct ScriptedEmbeddingFunction: EmbeddingFunction {
  let vectorFor: @Sendable ([Int32]) async throws -> [Float]

  init(vectorFor: @escaping @Sendable ([Int32]) async throws -> [Float]) {
    self.vectorFor = vectorFor
  }

  func embedding(for tokenIDs: [Int32]) async throws -> [Float] {
    try await vectorFor(tokenIDs)
  }
}

extension Container {
  // Stands in for the vocabulary in the app's bundle with the least that the tokenizer needs.
  func useBGESmallVocabulary() {
    loadBGESmallVocabulary.context(.test) { { "[UNK]\n[CLS]\n[SEP]" } }
  }

  func useBGESmall(
    _ function: ScriptedEmbeddingFunction,
    specialized: Bool = false,
    onLoad: @escaping @Sendable () -> Void = {}
  ) {
    useBGESmallVocabulary()
    loadBGESmallFunction.context(.test) {
      {
        onLoad()
        return LoadedEmbeddingFunction(function: function, specialized: specialized)
      }
    }
    loadBGESmallFunction.reset(.scope)
  }
}
