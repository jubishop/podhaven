// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Testing

@testable import PodHaven

@Suite("of BGESmall", .container, .timeLimit(.minutes(5)))
struct BGESmallTests {
  // The Simulator has no Core AI, so only My Mac runs the model itself.
  #if canImport(CoreAI)
  // The expected values come from the original PyTorch model.
  @Test("the bundled model gives the original model's vectors")
  func matchesOriginalModel() async throws {
    let bgeSmall = try await BGESmall.load()
    let short = try await bgeSmall.embedding(
      title: "Café culture",
      description: "How Vienna's coffee houses shaped modern science, art, and politics."
    )
    let sentence = "The history of science follows people who asked how the world works. "
    let long = try await bgeSmall.embedding(
      title: "The history of science follows people who asked how the world works",
      description: String(repeating: sentence, count: 59)
    )

    #expect(short.vector.count == 384)
    #expect(short.tokenCount < BGESmall.maximumTokenCount)
    #expect(long.tokenCount == BGESmall.maximumTokenCount)
    expect(short.vector, startsWith: [0.0448, 0.0709, 0.0338, -0.0024, 0.0306, 0.0014, -0.0034])
    expect(long.vector, startsWith: [0.0148, 0.0699, -0.0371, 0.0143, 0.018, -0.0393, 0.032])
    let similarity = zip(short.vector, long.vector).reduce(0) { $0 + $1.0 * $1.1 }
    #expect(abs(similarity - 0.6263) < 0.005)
  }

  private func expect(_ vector: [Float], startsWith expected: [Float]) {
    for (value, expected) in zip(vector, expected) {
      #expect(abs(value - expected) < 0.002)
    }
  }
  #else
  @Test("loading fails where Core AI is missing")
  func unavailable() async {
    await #expect(throws: BGESmall.BGESmallError.self) { try await BGESmall.load() }
  }
  #endif

  @Test("output that isn't a unit vector is refused")
  func refusesUnusableOutput() async throws {
    Container.shared.useBGESmall(ScriptedEmbeddingFunction { _ in [0.5, 0] })
    let bgeSmall = try await BGESmall.load()

    await #expect(throws: BGESmall.BGESmallError.self) {
      try await bgeSmall.embedding(title: "Title", description: "Description")
    }
  }
}
