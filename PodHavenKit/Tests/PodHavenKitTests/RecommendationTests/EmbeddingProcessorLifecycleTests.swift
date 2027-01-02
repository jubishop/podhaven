// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import SwiftUI
import Testing

@Suite("EmbeddingProcessor lifecycle coordination tests", .container)
struct EmbeddingProcessorLifecycleTests {
  @Test(
    "a cancelled background owner hands pending work to the waiting foreground drain",
    arguments: [false, true]
  )
  func cancelledOwnerResumesForeground(thermal: Bool) async throws {
    let fakeClock = Container.shared.fakeContinuousClock()
    fakeClock.freeze()
    let embedding = Container.shared.useEmbeddable(
      ScriptedEmbeddable { _ in
        fakeClock.advance(by: .seconds(1))
        return [1, 0, 0]
      }
    )
    Container.shared.embeddingWorkDemand.reset()
    let workDemand = Container.shared.embeddingWorkDemand()
    let scheduler = try #require(Container.shared.bgTaskScheduler() as? FakeBGTaskScheduler)
    let pacingSleeper = try #require(Container.shared.sleeper() as? FakeSleeper)
    let repo = try #require(Container.shared.recommendationRepo() as? FakeRecommendationRepo)
    let processor = Container.shared.embeddingProcessor()
    processor.register()
    defer { processor.handleScenePhaseChange(to: .background) }
    try await Wait.until(
      { scheduler.pendingIdentifiers.isEmpty },
      { "Initial demand reconciliation did not finish" }
    )
    let (_, episodes) = try await RecommendationHelpers.createPodcastWithEpisodes(count: 15)
    processor.workBecameAvailable()
    let identifier = try #require(scheduler.pendingIdentifiers.first)
    let task = try #require(scheduler.launchTask(withIdentifier: identifier))
    try await pacingSleeper.waitForSleepRequests(count: 1)

    // Cancellation ends the pacing sleep, and the owner keeps ownership while it
    // flushes the embeddings it finished.
    repo.armEmbeddingUpsertGate()
    defer { repo.releaseEmbeddingUpsertGate() }
    if thermal {
      processor.handleThermalPressureChange(to: .serious)
      processor.handleThermalPressureChange(to: .nominal)
    } else {
      task.expire()
    }
    try await Wait.until(
      { repo.isEmbeddingUpsertGateSuspended },
      { "Cancelled owner did not reach its flush" }
    )
    try await LogCapture.withSink { sink in
      processor.handleScenePhaseChange(to: .active)
      try await RecommendationHelpers.untilAdvancing({
        sink.captured()
          .contains {
            $0.message.contains("event=embeddingWorkSliceCompleted mode=foreground state=deferred")
          }
      }) {
        "Foreground drain did not defer to the cancelled owner"
      }
    }
    #expect(processor.isComputing)
    #expect(task.completionResults.isEmpty)

    repo.releaseEmbeddingUpsertGate()
    try await RecommendationHelpers.untilAdvancing(
      { !workDemand.hasWork },
      { "Cancelled owner lost the foreground retry; pending work needs another trigger" }
    )
    let pending = try await Container.shared.recommendationRepo()
      .episodesNeedingEmbeddings(
        revision: embedding.revision
      )
    #expect(Set(pending).isDisjoint(with: episodes.map(\.id)))
    #expect(task.completionResults == [false])
  }
}
