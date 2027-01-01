// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of BGESmall", .container, .timeLimit(.minutes(5)))
struct BGESmallTests {
  // bin/check-embedding-model runs the model itself on the Mac, since the Simulator has no Core AI.
  @Test("loading fails where Core AI is missing")
  func unavailable() async {
    await #expect(throws: BGESmall.BGESmallError.self) { try await BGESmall.load() }
  }

  @Test("output that isn't a unit vector is refused")
  func refusesUnusableOutput() async throws {
    Container.shared.useBGESmall(ScriptedEmbeddingFunction { _ in [0.5, 0] })
    let bgeSmall = try await BGESmall.load()

    await #expect(throws: BGESmall.BGESmallError.self) {
      try await bgeSmall.embedding(title: "Title", description: "Description")
    }
  }
}
