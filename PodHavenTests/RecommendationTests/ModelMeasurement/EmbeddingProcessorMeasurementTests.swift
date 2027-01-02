// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import SwiftUI
import Testing

@testable import PodHaven

@Suite("of EmbeddingProcessor measuring models", .container, .timeLimit(.minutes(5)))
struct EmbeddingProcessorMeasurementTests {
  private let measured = AsyncLatch<Void>()

  init() {
    AppInfo.environment = .testFlight
    let measured = measured
    Container.shared.useBGESmall(
      ScriptedEmbeddingFunction { _ in
        measured.open(())
        return [1, 0]
      }
    )
  }

  private func register(_ processor: EmbeddingProcessor) {
    processor.register { await Container.shared.embeddingModelMeasurement().measure(pacer: $0) }
  }

  @Test("a background grant measures the models once its own work is done")
  func backgroundGrant() async throws {
    let (_, episodes) = try await RecommendationHelpers.createPodcastWithEpisodes(count: 2)
    let scheduler = try #require(Container.shared.bgTaskScheduler() as? FakeBGTaskScheduler)
    let processor = Container.shared.embeddingProcessor()

    try await LogCapture.withSink { sink in
      register(processor)
      let task = try #require(
        scheduler.launchTask(
          withIdentifier: "\(AppInfo.bundleIdentifier).embeddingComputation"
        )
      )
      try await task.completed.wait()

      #expect(task.completionResults == [true])
      let events = sink.captured().map(\.message)
        .filter { $0.contains("event=queueSpeed ") || $0.contains("event=embeddingModelSpeed ") }
      #expect(events.count == 3)
      #expect(events.first?.contains("event=queueSpeed queue=embeddings") == true)
      #expect(
        events.dropFirst().allSatisfy { $0.contains("appState=background outcome=completed") }
      )
    }
    let embeddings = try await Container.shared.recommendationRepo()
      .embeddings(for: episodes.map(\.id))
    #expect(embeddings.count == 2)
  }

  @Test("the foreground measures the models once no episode is left to embed")
  func foregroundDrain() async throws {
    let (_, episodes) = try await RecommendationHelpers.createPodcastWithEpisodes(count: 2)
    let processor = Container.shared.embeddingProcessor()

    register(processor)
    processor.handleScenePhaseChange(to: .active)
    defer { processor.handleScenePhaseChange(to: .background) }
    try await RecommendationHelpers.untilAdvancing(
      { measured.isOpen },
      { "The foreground never measured the models" }
    )

    let embeddings = try await Container.shared.recommendationRepo()
      .embeddings(for: episodes.map(\.id))
    #expect(embeddings.count == 2)
  }
}
