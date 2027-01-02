// Copyright Justin Bishop, 2026

public import Foundation
public import NaturalLanguage
public import PodHavenData
import PodHavenKit

public final class RecoveringEmbeddable: Embeddable, Sendable {
  public typealias Completion = @Sendable (NLContextualEmbedding.AssetsResult, (any Error)?) -> Void

  private struct State {
    var assetsAvailable: Bool
    var failuresRemaining: Int
    var loadCount = 0
    var requestCount = 0
    var vectorCount = 0
    var completions: [Completion] = []
  }

  public let revision = 17
  private let state: ThreadSafe<State>
  public let automaticResult: NLContextualEmbedding.AssetsResult?
  public let requestError: (any Error)?

  public static var compilationError: NSError {
    NSError(
      domain: "NLNaturalLanguageErrorDomain",
      code: 7,
      userInfo: [NSLocalizedDescriptionKey: "Embedding model requires compilation"]
    )
  }

  public init(
    assetsAvailable: Bool = true,
    loadFailures: Int = 0,
    automaticResult: NLContextualEmbedding.AssetsResult? = nil,
    requestError: (any Error)? = nil
  ) {
    state = ThreadSafe(State(assetsAvailable: assetsAvailable, failuresRemaining: loadFailures))
    self.automaticResult = automaticResult
    self.requestError = requestError
  }

  public var hasAvailableAssets: Bool { state { $0.assetsAvailable } }
  public var loadCount: Int { state { $0.loadCount } }
  public var requestCount: Int { state { $0.requestCount } }
  public var vectorCount: Int { state { $0.vectorCount } }

  public func load() throws {
    let fails = state { state in
      state.loadCount += 1
      guard state.failuresRemaining > 0 else { return false }
      state.failuresRemaining -= 1
      return true
    }
    if fails { throw Self.compilationError }
  }

  public func requestAssets(completionHandler: @escaping Completion) {
    state {
      $0.requestCount += 1
      $0.completions.append(completionHandler)
    }
    if let automaticResult { completeNextRequest(automaticResult, error: requestError) }
  }

  @discardableResult
  public func completeNextRequest(
    _ result: NLContextualEmbedding.AssetsResult,
    error: (any Error)? = nil
  ) -> Completion? {
    let completion = state { state -> Completion? in
      guard !state.completions.isEmpty else { return nil }
      if result == .available, error == nil { state.assetsAvailable = true }
      return state.completions.removeFirst()
    }
    completion?(result, error)
    return completion
  }

  public func embeddingResult(for string: String) throws -> any EmbeddableResult {
    state { $0.vectorCount += 1 }
    return FakeEmbeddingResult(vectors: [[1, 0, 0]])
  }
}
