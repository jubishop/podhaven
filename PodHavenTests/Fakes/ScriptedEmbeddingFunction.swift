// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation

@testable import PodHaven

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
  func useBGESmall(
    _ function: ScriptedEmbeddingFunction,
    specialized: Bool = false,
    onLoad: @escaping @Sendable () -> Void = {}
  ) {
    loadBGESmallFunction.context(.test) {
      {
        onLoad()
        return LoadedEmbeddingFunction(function: function, specialized: specialized)
      }
    }
    loadBGESmallFunction.reset(.scope)
  }
}
