// Copyright Justin Bishop, 2026

import FactoryKit
import FactoryTesting
import Foundation
import GRDB
import Testing

@testable import PodHaven

@Suite("of test container lifetime", .container)
struct ContainerLifetimeTests {
  private struct Dependencies: Sendable {
    weak let container: Container?
    weak let database: (any DatabaseWriter)?
  }

  @Test("a finished test releases its container and its database")
  func releasesContainerAndDatabase() async throws {
    var dependencies: Dependencies?
    try await ContainerTrait<Container>.container
      .provideScope(
        for: try #require(Test.current),
        testCase: Test.Case.current
      ) {
        dependencies = Dependencies(
          container: Container.shared,
          database: Container.shared.appDB().unsafeTestDB
        )
        let podcastSeries = try await Container.shared.repo()
          .insertSeries(
            UnsavedPodcastSeries(
              unsavedPodcast: try Create.unsavedPodcast(),
              unsavedEpisodes: [Create.unsavedEpisode()]
            )
          )
        let episodeIDs = podcastSeries.episodes.map(\.id)
        try await Container.shared.queue().append(episodeIDs)
        let queued = try await Container.shared.observatory().queuedPodcastEpisodes(limit: 10).get()
        #expect(queued.map(\.id) == episodeIDs)
      }

    // An observation's tasks finish after the test's scope ends.
    let finished = try #require(dependencies)
    try await Wait.until(
      { finished.container == nil && finished.database == nil },
      {
        "Container released: \(finished.container == nil), "
          + "database released: \(finished.database == nil)"
      }
    )
  }

  @Test("a suite's container trait checks that each test releases its container")
  func suitesCheckRelease() {
    let trait: any SuiteTrait = .container
    #expect(trait is TestContainerTrait)
  }

  @Test("a finished test cancels the long-lived tasks it started")
  func cancelsLongLivedTasks() async throws {
    let started = AsyncLatch<Void>()
    try await TestContainerTrait()
      .provideScope(for: try #require(Test.current), testCase: Test.Case.current) {
        Container.shared.longLivedTasks()
          .run {
            started.open()
            for await _ in Container.shared.sharedState().$onDeck.stream() {}
          }
        try await started.wait()
      }
  }

  @Test("a test whose container outlives it fails")
  func failsWhenContainerOutlivesTest() async throws {
    let retained = ThreadSafe<Container?>(nil)
    let test = try #require(Test.current)
    await withKnownIssue {
      try await TestContainerTrait(releaseAttempts: 1)
        .provideScope(for: test, testCase: Test.Case.current) {
          retained(Container.shared)
        }
    }
    retained(nil)
  }
}
