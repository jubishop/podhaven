// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of NewEpisodeAutomationStore tests", .container)
struct NewEpisodeAutomationStoreTests {
  @DynamicInjected(\.appDB) private var appDB
  @DynamicInjected(\.newEpisodeAutomationStore) private var store
  @DynamicInjected(\.repo) private var repo

  @Test("unfinished automations hold only their own podcast's jobs")
  func unfinishedAutomationsHoldOwnJobs() async throws {
    var insertedJobs: Set<Set<NewEpisodeAutomationJob>> = []
    for _ in 0..<2 {
      let series = try await repo.insertSeries(
        UnsavedPodcastSeries(
          unsavedPodcast: try Create.unsavedPodcast(
            subscriptionDate: Date(),
            cacheAllEpisodes: .cache,
            notifyNewEpisodes: true
          ),
          unsavedEpisodes: [try Create.unsavedEpisode()]
        )
      )
      let automation = try await appDB.writer.write { db in
        try NewEpisodeAutomationStore.insert(Array(series.episodes), of: series.podcast, in: db)
      }
      #expect(automation.jobs.count == 2)
      insertedJobs.insert(automation.jobs)
    }

    let unfinished = try await store.unfinished()

    #expect(unfinished.count == 2)
    #expect(Set(unfinished.map(\.jobs)) == insertedJobs)
  }
}
