// Copyright Justin Bishop, 2026

import Foundation
public import NaturalLanguage
public import PodHavenData

// Embeddable whose output is driven by a caller-supplied closure so tests
// can engineer specific similarity relationships between signals and candidates.
// `FakeEmbeddable` hashes the string to produce a pseudo-random vector, which
// makes similarity-based behavior untestable.
public struct ScriptedEmbeddable: Embeddable, Sendable {
  public var hasAvailableAssets = true
  public let revision: Int

  public let vectorFor: @Sendable (String) -> [Double]

  // Returns a non-nil error to simulate an embedding failure for matching text.
  public let errorFor: @Sendable (String) -> (any Error)?

  public init(
    revision: Int = 1,
    defaultVector: [Double] = [1, 0, 0],
    errorFor: @escaping @Sendable (String) -> (any Error)? = { _ in nil },
    vectorFor: @escaping @Sendable (String) -> [Double]
  ) {
    self.revision = revision
    self.errorFor = errorFor
    self.vectorFor = { text in
      let vector = vectorFor(text)
      return vector.isEmpty ? defaultVector : vector
    }
  }

  public func load() throws {}

  public func requestAssets(
    completionHandler completion:
      @escaping @Sendable (NLContextualEmbedding.AssetsResult, (any Error)?) -> Void
  ) {
    completion(hasAvailableAssets ? .available : .notAvailable, nil)
  }

  public func embeddingResult(for string: String) throws -> any EmbeddableResult {
    if let error = errorFor(string) { throw error }
    return FakeEmbeddingResult(text: string, vector: vectorFor(string))
  }
}
