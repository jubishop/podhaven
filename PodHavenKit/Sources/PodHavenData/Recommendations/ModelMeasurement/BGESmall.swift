// Copyright Justin Bishop, 2026

package import FactoryKit
import Foundation

#if canImport(CoreAI)
package import CoreAI
#endif

// A model that gives one text's embedding from its token IDs.
package protocol EmbeddingFunction: Sendable {
  func embedding(for tokenIDs: [Int32]) async throws -> [Float]
}

package struct LoadedEmbeddingFunction: Sendable {
  let function: any EmbeddingFunction
  // Whether this load had to specialize the model for the device, which later loads reuse.
  let specialized: Bool

  package init(function: any EmbeddingFunction, specialized: Bool) {
    self.function = function
    self.specialized = specialized
  }
}

extension Container {
  package var loadBGESmallVocabulary: Factory<@Sendable () throws -> String> {
    Factory(self) { BGESmall.loadVocabulary }
  }

  package var loadBGESmallFunction: Factory<@Sendable () async throws -> LoadedEmbeddingFunction> {
    Factory(self) { BGESmall.loadFunction }.scope(.cached)
  }
}

package struct BGESmall: Sendable {
  package struct Embedding: Sendable {
    package let vector: [Float]
    package let tokenCount: Int
  }

  package enum BGESmallError: Error {
    case missingFile(String)
    case missingFunction
    case missingOutput
    case unavailable
    case unusableOutput(length: Float)
  }

  package static let maximumTokenCount = 512

  let specialized: Bool
  private let function: any EmbeddingFunction
  private let tokenizer: WordPieceTokenizer

  package static func load() async throws -> BGESmall {
    let vocabulary = try Container.shared.loadBGESmallVocabulary()()
    let loaded = try await Container.shared.loadBGESmallFunction()()
    return BGESmall(
      specialized: loaded.specialized,
      function: loaded.function,
      tokenizer: try WordPieceTokenizer(vocabulary: vocabulary)
    )
  }

  package func embedding(title: String, description: String) async throws -> Embedding {
    let tokenIDs = tokenizer.tokenIDs(
      for: "\(title). \(description)",
      limit: Self.maximumTokenCount
    )
    let vector = try await function.embedding(for: tokenIDs)
    let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
    guard abs(length - 1) < 0.01 else { throw BGESmallError.unusableOutput(length: length) }
    return Embedding(vector: vector, tokenCount: tokenIDs.count)
  }

  private static func file(_ name: String) throws -> URL {
    guard let folder = Bundle.main.url(forResource: "BGESmall", withExtension: nil)
    else { throw BGESmallError.missingFile(name) }
    return folder.appending(path: name)
  }

  @Sendable fileprivate static func loadVocabulary() throws -> String {
    try String(contentsOf: file("vocab.txt"), encoding: .utf8)
  }

  // On the CPU alone, since iOS keeps background apps off the GPU and the Neural Engine.
  @Sendable fileprivate static func loadFunction() async throws -> LoadedEmbeddingFunction {
    #if canImport(CoreAI)
    let url = try file("model.aimodel")
    var options = SpecializationOptions.cpuOnly
    options.expectFrequentReshapes = true
    let cached = try AIModelCache.default.model(for: url, options: options)
    let model =
      if let cached { cached } else { try await AIModel(contentsOf: url, options: options) }
    guard let function = try model.loadFunction(named: "main")
    else { throw BGESmallError.missingFunction }
    return LoadedEmbeddingFunction(function: function, specialized: cached == nil)
    #else
    throw BGESmallError.unavailable
    #endif
  }
}

#if canImport(CoreAI)
extension InferenceFunction: EmbeddingFunction {
  package func embedding(for tokenIDs: [Int32]) async throws -> [Float] {
    let input = NDArray(scalars: tokenIDs, shape: [1, tokenIDs.count])
    var outputs = try await run(inputs: ["input_ids": input])
    guard let output = outputs.remove("embedding")?.ndArray
    else { throw BGESmall.BGESmallError.missingOutput }
    let view = output.view(as: Float.self)
    guard let elements = view.contiguousElements
    else { throw BGESmall.BGESmallError.missingOutput }
    return elements.indices.map { elements[$0] }
  }
}
#endif
