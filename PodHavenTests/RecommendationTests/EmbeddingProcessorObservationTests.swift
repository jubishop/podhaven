// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import NaturalLanguage
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import SwiftUI
import Testing

@testable import PodHaven

@Suite("EmbeddingProcessor foreground observation tests", .container)
struct EmbeddingProcessorObservationTests {
  @DynamicInjected(\.observatory) private var observatory
  @DynamicInjected(\.recommendationRepo) private var recommendationRepo
  @DynamicInjected(\.contextualEmbedding) private var contextualEmbedding

  @Test("foreground observation starts before loading available assets")
  func foregroundObservationStartsBeforeLoadingAvailableAssets() async throws {
    let fakeObservatory = try #require(observatory as? FakeObservatory)
    let eventOrder = ThreadSafe<[String]>([])
    let dbReader = Container.shared.appDB().unsafeTestDB
    fakeObservatory.embeddingWorkSignalScript([
      {
        ValueObservation.tracking { db in
          _ = try Episode.fetchCount(db)
          eventOrder { $0.append("observation") }
          return (
            latestEpisodeContentUpdate: nil,
            latestPodcastContentUpdate: nil
          )
        }
        .values(in: dbReader)
      }
    ])

    Container.shared.useEmbeddable(
      AssetLoadOrderingEmbeddable {
        eventOrder { $0.append("load") }
      }
    )
    Container.shared.embeddingWorkDemand.reset()

    let processor = Container.shared.embeddingProcessor()
    processor.handleScenePhaseChange(to: .active)

    try await Wait.until(
      { eventOrder().count >= 2 },
      { "Foreground startup did not both observe embedding work and load assets" }
    )
    #expect(Array(eventOrder().prefix(2)) == ["observation", "load"])

    processor.handleScenePhaseChange(to: .background)
  }

  @Test("repeated .active is idempotent — one task at a time")
  func repeatedActiveIsIdempotent() async throws {
    let fakeObservatory = try #require(observatory as? FakeObservatory)
    let (_, episodes) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 2,
      podcastTitle: "Idempotent"
    )

    let processor = Container.shared.embeddingProcessor()
    processor.handleScenePhaseChange(to: .active)
    processor.handleScenePhaseChange(to: .active)
    processor.handleScenePhaseChange(to: .active)

    try await waitForEmbeddings(
      of: episodes,
      reason: "Episodes not embedded after repeated .active"
    )

    // Verify the single-task guard: three .active calls but only one
    // observatory subscription. Without the `guard task == nil` in
    // startForegroundObservation, this would be 3.
    _ = try fakeObservatory.expectCalls(methodName: "embeddingWorkSignal", count: 1)

    processor.handleScenePhaseChange(to: .background)
  }

  @Test("foreground observation retries after a transient failure")
  func observationRetriesAfterFailure() async throws {
    let fakeObservatory = try #require(observatory as? FakeObservatory)
    let dbReader = Container.shared.appDB().unsafeTestDB
    fakeObservatory.embeddingWorkSignalScript([
      {
        ValueObservation.tracking {
          _ -> (
            latestEpisodeContentUpdate: Date?,
            latestPodcastContentUpdate: Date?
          ) in
          throw TestError.simulatedFailure
        }
        .values(in: dbReader)
      }
    ])

    let (_, episodes) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 2,
      podcastTitle: "Retry"
    )

    let processor = Container.shared.embeddingProcessor()
    processor.handleScenePhaseChange(to: .active)

    let recommendationRepo = self.recommendationRepo
    let revision = contextualEmbedding.revision
    let episodeIDs = Set(episodes.map(\.id))
    try await RecommendationHelpers.untilAdvancing(
      {
        let pending = try await recommendationRepo.episodesNeedingEmbeddings(revision: revision)
        return Set(pending).intersection(episodeIDs).isEmpty
      },
      { "Foreground observation did not recover after failure" }
    )

    processor.handleScenePhaseChange(to: .background)
  }

  @Test(
    "an older thermal suspension preserves the observer after recovery",
    arguments: [false, true]
  )
  func suspensionFinishingAfterRecovery(cycleScene: Bool) async throws {
    let processor = Container.shared.embeddingProcessor()
    let repo = Container.shared.recommendationRepo()
    let workDemand = Container.shared.embeddingWorkDemand()
    let fakeObservatory = try #require(Container.shared.observatory() as? FakeObservatory)
    let (initialPodcast, initialEpisodes) =
      try await RecommendationHelpers.createPodcastWithEpisodes(
        count: 1,
        podcastTitle: "Before overlapping lifecycle changes"
      )
    let initialEpisode = try #require(initialEpisodes.first)
    try await Container.shared.appDB().unsafeTestDB
      .write { db in
        let initialDate = Date.now.addingTimeInterval(-60)
        try Episode.filter(key: initialEpisode.id)
          .updateAll(db, Episode.Columns.contentUpdatedAt.set(to: initialDate))
        try Podcast.filter(key: initialPodcast.id)
          .updateAll(db, Podcast.Columns.contentUpdatedAt.set(to: initialDate))
      }

    processor.handleScenePhaseChange(to: .active)
    defer { processor.handleScenePhaseChange(to: .background) }
    try await RecommendationHelpers.untilAdvancing(
      {
        try await repo.embedding(for: initialEpisode.id) != nil && !workDemand.hasWork
      },
      { "Initial foreground work did not complete" }
    )

    let recovered = ThreadSafe(false)
    let onCapture: @Sendable (LogCapture.Captured) -> Void = { event in
      guard event.message == "Suspending embedding work for thermal pressure=serious" else {
        return
      }
      if cycleScene { processor.handleScenePhaseChange(to: .background) }
      processor.handleThermalPressureChange(to: .nominal)
      if cycleScene { processor.handleScenePhaseChange(to: .active) }
      recovered(true)
    }
    try await LogCapture.withSink(onCapture: onCapture) { _ in
      processor.handleThermalPressureChange(to: .serious)
      #expect(recovered())

      let (_, episodes) = try await RecommendationHelpers.createPodcastWithEpisodes(
        count: 1,
        podcastTitle: "After overlapping lifecycle changes"
      )
      let episode = try #require(episodes.first)
      try await RecommendationHelpers.untilAdvancing({
        try await repo.embedding(for: episode.id) != nil && !workDemand.hasWork
      }) {
        "Recovered observer did not process new work without an extra lifecycle cycle"
      }
    }

    _ = try fakeObservatory.expectCalls(
      methodName: "embeddingWorkSignal",
      count: cycleScene ? 2 : 1
    )
  }

  @Test(
    "suspension cancels observation and one resumption drains retained demand",
    arguments: [false, true]
  )
  func suspensionCancelsObservation(thermal: Bool) async throws {
    let processor = Container.shared.embeddingProcessor()
    let repo = Container.shared.recommendationRepo()
    let workDemand = Container.shared.embeddingWorkDemand()
    let fakeObservatory = try #require(Container.shared.observatory() as? FakeObservatory)
    let reader = Container.shared.appDB().unsafeTestDB
    let cancellations = ThreadSafe(0)
    fakeObservatory.embeddingWorkSignalScript(
      (0..<2)
        .map { _ in
          { @Sendable in
            ValueObservation.tracking { db in
              (
                latestEpisodeContentUpdate: Date(
                  timeIntervalSince1970: Double(try Episode.fetchCount(db))
                ),
                latestPodcastContentUpdate: Optional<Date>.none
              )
            }
            .handleEvents(didCancel: { cancellations { $0 += 1 } })
            .values(in: reader)
          }
        }
    )

    processor.handleScenePhaseChange(to: .active)
    defer { processor.handleScenePhaseChange(to: .background) }
    try await RecommendationHelpers.untilAdvancing(
      { !workDemand.hasWork },
      { "Initial observer did not reconcile demand" }
    )

    if thermal {
      processor.handleThermalPressureChange(to: .critical)
    } else {
      processor.handleScenePhaseChange(to: .background)
    }
    try await Wait.until(
      { cancellations() == 1 },
      { "Suspension left its foreground observer subscribed" }
    )

    let (_, episodes) = try await RecommendationHelpers.createPodcastWithEpisodes(count: 1)
    let episode = try #require(episodes.first)
    processor.workBecameAvailable()
    #expect(workDemand.hasWork)
    #expect(try await repo.embedding(for: episode.id) == nil)
    _ = try fakeObservatory.expectCalls(methodName: "embeddingWorkSignal", count: 1)

    if thermal { processor.handleThermalPressureChange(to: .nominal) }
    processor.handleScenePhaseChange(to: .active)
    processor.handleScenePhaseChange(to: .active)
    try await RecommendationHelpers.untilAdvancing(
      {
        try await repo.embedding(for: episode.id) != nil && !workDemand.hasWork
      },
      { "Retained demand did not complete on the first resumption" }
    )
    _ = try fakeObservatory.expectCalls(methodName: "embeddingWorkSignal", count: 2)
    #expect(cancellations() == 1)
    processor.handleScenePhaseChange(to: .background)
    try await Wait.until(
      { cancellations() == 2 },
      { "Final backgrounding left an observer subscribed" }
    )
  }

  // MARK: - Helpers

  private func waitForEmbeddings(of episodes: [Episode], reason: String) async throws {
    let recommendationRepo = self.recommendationRepo
    let revision = contextualEmbedding.revision
    let episodeIDs = Set(episodes.map(\.id))
    // The drain runs behind a Debounce, so advance the FakeSleeper each poll to
    // fire whatever sleep is currently armed.
    try await RecommendationHelpers.untilAdvancing(
      {
        let pending = try await recommendationRepo.episodesNeedingEmbeddings(revision: revision)
        return Set(pending).intersection(episodeIDs).isEmpty
      },
      { reason }
    )
  }
}

private struct AssetLoadOrderingEmbeddable: Embeddable {
  let hasAvailableAssets = true
  let revision = 1
  let recordLoad: @Sendable () -> Void

  func load() throws {
    recordLoad()
  }

  func requestAssets(
    completionHandler _:
      @escaping @Sendable (NLContextualEmbedding.AssetsResult, (any Error)?) -> Void
  ) {}

  func embeddingResult(for _: String) throws -> any EmbeddableResult {
    throw TestError.simulatedFailure
  }
}
