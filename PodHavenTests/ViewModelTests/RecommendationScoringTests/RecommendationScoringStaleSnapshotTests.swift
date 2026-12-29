// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Testing

@testable import PodHaven

// Regression tests for the recommendation-score fan-out OOM.
@Suite(
  "of recommendation scoring stale-snapshot publish tests",
  .container,
  .timeLimit(.minutes(5))
)
@MainActor final class RecommendationScoringStaleSnapshotTests {
  @DynamicInjected(\.recommendationEngine) private var recommendationEngine
  @DynamicInjected(\.recommendationRepo) private var recommendationRepo
  @DynamicInjected(\.repo) private var repo

  private var fakeRecommendationRepo: FakeRecommendationRepo {
    recommendationRepo as! FakeRecommendationRepo
  }

  private let newGUID = GUID("target-4")

  @Test("a list change under rec-score sort starts a scoring pass against the new entries")
  func listChangeStartsScoringPassAgainstNewEntries() async throws {
    let (_, podcast, initialIDs) = try await showRecSortedPodcast()

    let newEpisodeID = try await addEpisode(to: podcast)

    // No time advances, so no rebuild's `$scoringRevision` bump can start it.
    try await fakeRecommendationRepo.awaitEmbeddingsRead(
      matching: initialIDs.union([newEpisodeID])
    )
  }

  @Test(
    "a scoring pass against a stale list-identity must not overwrite scores from a newer pass"
  )
  func staleListIdentityMustNotOverwriteNewerScores() async throws {
    let (viewModel, podcast, initialIDs) = try await showRecSortedPodcast()
    await RecommendationScoringTestHelpers.drainRecommendationSleeper()

    let fakeRepo = fakeRecommendationRepo
    fakeRepo.armEmbeddingsGate(matching: initialIDs)
    recommendationEngine.$scoringRevision.update { $0 += 1 }

    try await RecommendationHelpers.untilAdvancing(
      priority: .userInitiated,
      { fakeRepo.isEmbeddingsGateSuspended },
      { "Expected scoring pass to suspend on gated embeddings call before list change." }
    )

    let newEpisodeID = try await addEpisode(to: podcast)
    let expectedIDs = initialIDs.union([newEpisodeID])

    // With the stale pass parked and the new episode not yet embedded, only
    // the list change can start this pass.
    try await fakeRepo.awaitEmbeddingsRead(matching: expectedIDs)
    #expect(fakeRepo.isEmbeddingsGateSuspended)

    let newEpisode = try #require(try await repo.episode(newEpisodeID))
    try await RecommendationHelpers.embedEpisodes(
      [newEpisode],
      embeddable: RecommendationScoringTestHelpers.scoringEmbeddable()
    )
    await RecommendationScoringTestHelpers.drainRecommendationSleeper()

    try await RecommendationHelpers.untilAdvancing(
      priority: .userInitiated,
      { @MainActor in
        Set(viewModel.episodeList.filteredEntries.compactMap(\.episodeID)) == expectedIDs
      },
      { @MainActor in
        """
        Expected the newer pass to score all five episodes once the new one is embedded.
        filteredEntries: \(viewModel.episodeList.filteredEntries.compactMap(\.episodeID))
        """
      }
    )

    // The stale pass scored only the initial four, so applying it would hide
    // the new episode again.
    fakeRepo.releaseEmbeddingsGate()
    try await fakeRepo.awaitEmbeddingsGateFinished()
    do {
      try await Wait.until(
        maxAttempts: 50,
        countLatePolls: true,
        delay: .milliseconds(20),
        priority: .userInitiated,
        { @MainActor in
          Set(viewModel.episodeList.filteredEntries.compactMap(\.episodeID)) != expectedIDs
        },
        { "regression sentinel — see Issue.record below" }
      )
      Issue.record(
        """
        Stale scoring pass overwrote scores from the newer list-identity.
        filteredEntries: \(viewModel.episodeList.filteredEntries.compactMap(\.episodeID))
        """
      )
    } catch {
      // Expected timeout: the stale pass was dropped.
    }
  }

  // MARK: - Helpers

  private func showRecSortedPodcast() async throws
    -> (PodcastDetailViewModel, Podcast, Set<Episode.ID>)
  {
    let embeddable = RecommendationScoringTestHelpers.scoringEmbeddable()
    try await RecommendationScoringTestHelpers.primeEngine(with: embeddable)

    // The Up Next pool rebuild reads embeddings for every candidate. A candidate
    // outside this podcast keeps that read from matching the podcast's, so the
    // gate and the waits see only the view model's own scoring.
    let (_, bystanders) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 1,
      podcastTitle: "Bystander",
      podcastDescription: "Bystander",
      episodeDescriptions: ["Bystander"]
    )
    try await RecommendationHelpers.embedEpisodes(bystanders, embeddable: embeddable)

    let feedURL = FeedURL(URL(string: "https://example.com/stale-snapshot.rss")!)
    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(
          feedURL: feedURL,
          title: "Target",
          description: "Target"
        ),
        unsavedEpisodes: try (0..<4)
          .map { index in
            try Create.unsavedEpisode(
              guid: GUID("target-\(index)"),
              title: "Target \(index)",
              pubDate: Date(timeIntervalSince1970: TimeInterval(100 * (index + 1))),
              description: "Target \(index)"
            )
          }
      )
    )
    let savedEpisodes = Array(savedSeries.episodes)
    try await RecommendationHelpers.embedEpisodes(savedEpisodes, embeddable: embeddable)
    _ = try await RecommendationHelpers.startAndWaitForScores(for: savedEpisodes)

    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))
    try await PodcastDetailTestHelpers.appear(viewModel)

    let initialIDs = Set(savedEpisodes.map(\.id))
    try await Wait.until(
      priority: .userInitiated,
      { @MainActor in
        viewModel.saved
          && Set(viewModel.episodeList.allEntries.compactMap(\.episodeID)) == initialIDs
      },
      { @MainActor in
        """
        Expected all four target episodes to load before sorting.
        ids: \(viewModel.episodeList.allEntries.compactMap(\.episodeID))
        """
      }
    )

    viewModel.currentSortMethod = .recommendationScore
    try await RecommendationHelpers.untilAdvancing(
      priority: .userInitiated,
      { @MainActor in
        Set(viewModel.episodeList.filteredEntries.compactMap(\.episodeID)) == initialIDs
      },
      { @MainActor in
        """
        Expected rec-score sort to apply against the initial four episodes.
        filteredEntries: \(viewModel.episodeList.filteredEntries.compactMap(\.episodeID))
        """
      }
    )

    return (viewModel, savedSeries.podcast, initialIDs)
  }

  private func addEpisode(to podcast: Podcast) async throws -> Episode.ID {
    try await repo.updateSeriesFromFeed(
      podcast: podcast,
      updatedPodcast: nil,
      unsavedEpisodes: [
        try Create.unsavedEpisode(
          guid: newGUID,
          title: "Target 4",
          pubDate: Date(timeIntervalSince1970: 500),
          description: "Target 4"
        )
      ],
      existingEpisodes: []
    )
    let series = try #require(try await repo.podcastSeriesDetail(podcast.id))
    return try #require(series.episodes.first { $0.mediaGUID.guid == newGUID }).id
  }
}
