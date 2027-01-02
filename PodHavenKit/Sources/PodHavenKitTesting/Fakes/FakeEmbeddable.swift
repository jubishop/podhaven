// Copyright Justin Bishop, 2026

import Foundation
public import NaturalLanguage
public import PodHavenData

public struct FakeEmbeddable: Embeddable, Sendable {
  public var hasAvailableAssets = true
  public let revision: Int = 1

  public init() {}

  public func load() throws {}

  public func requestAssets(
    completionHandler completion:
      @escaping @Sendable (NLContextualEmbedding.AssetsResult, (any Error)?) -> Void
  ) {
    completion(hasAvailableAssets ? .available : .notAvailable, nil)
  }

  public func embeddingResult(for string: String) throws -> any EmbeddableResult {
    // Deterministic vector based on text hash
    let hash = abs(string.hashValue)
    let vector: [Double] = [
      Double(hash % 100) / 100.0,
      Double((hash / 100) % 100) / 100.0,
      Double((hash / 10000) % 100) / 100.0,
    ]
    return FakeEmbeddingResult(text: string, vector: vector)
  }
}

public struct FakeEmbeddingResult: EmbeddableResult {
  public let vectors: [[Double]]

  public init(vectors: [[Double]]) {
    self.vectors = vectors
  }

  // NLContextualEmbedding yields no token vectors for blank text.
  public init(text: String, vector: [Double]) {
    vectors = text.allSatisfy(\.isWhitespace) ? [] : [vector]
  }

  public func enumerateTokenVectors(
    in range: Range<String.Index>,
    using block: ([Double], Range<String.Index>) -> Bool
  ) {
    for vector in vectors where !block(vector, range) {
      break
    }
  }
}
