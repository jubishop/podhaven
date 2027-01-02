// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKitTesting
import Semaphore
import Tagged
import Testing

// Regression coverage for SwiftUI destination-builder churn: transient
// PodcastDetailViewModel instances must not start any long-lived async
// work in `init` — observation belongs to the kept (appeared) model only, as
// does the share-artwork loading that ShareArtworkTests covers.
enum NonSavedSeed: Sendable, CaseIterable, CustomTestStringConvertible {
  case listed
  case unsavedDisplayed
  case unsavedSeries

  var testDescription: String {
    switch self {
    case .listed: return "listed-podcast bridge"
    case .unsavedDisplayed: return "unsaved displayed podcast"
    case .unsavedSeries: return "unsaved podcast series"
    }
  }

  @MainActor
  func makeViewModel(repo: any Databasing) async throws -> PodcastDetailViewModel {
    switch self {
    case .listed:
      let savedSeries = try await repo.insertSeries(
        UnsavedPodcastSeries(
          unsavedPodcast: try Create.unsavedPodcast(title: "Listed Init")
        )
      )
      let listablePodcast = try await PodcastDetailTestHelpers.fetchListablePodcast(savedSeries.id)
      return PodcastDetailViewModel(listedPodcast: ListedPodcast(saved: listablePodcast))
    case .unsavedDisplayed:
      return PodcastDetailViewModel(
        podcast: DisplayedPodcast(try Create.unsavedPodcast(title: "Unsaved Init"))
      )
    case .unsavedSeries:
      return PodcastDetailViewModel(
        unsavedPodcastSeries: UnsavedPodcastSeries(
          unsavedPodcast: try Create.unsavedPodcast(title: "Series Init")
        )
      )
    }
  }
}

@Suite("of PodcastDetailViewModel lifecycle tests", .container, .timeLimit(.minutes(5)))
@MainActor final class LifecycleTests {
  @DynamicInjected(\.observatory) private var observatory
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.fakePodcastFeedSession) private var feedSession
  @DynamicInjected(\.fakeObservatory) private var fakeObservatory
  @DynamicInjected(\.fakeRecommendationRepo) private var fakeRecommendationRepo

  @Test("init for a saved displayed podcast does not start an observation task")
  func initForSavedDisplayedPodcastDoesNotStartObservation() async throws {
    let savedPodcast = try await Create.podcast(title: "Saved Init")

    _ = PodcastDetailViewModel(podcast: DisplayedPodcast(savedPodcast))

    fakeObservatory.clearAllCalls()
    try await yieldForSpuriousAsyncWork()

    _ = try fakeObservatory.expectCalls(methodName: "podcastSeriesDetail", count: 0)
  }

  // Scope-coverage: the listed/unsaved seeds have no `savedSeries.id`,
  // so the pre-fix `startObservation(state.savedSeries?.id)` no-op'd and
  // these would have passed before the fix. Pin them so a future
  // regression that learns to start observation for non-saved states
  // can't sneak in.
  @Test(
    "init for a non-saved seed does not start an observation task",
    arguments: NonSavedSeed.allCases
  )
  func initForNonSavedSeedDoesNotStartObservation(seed: NonSavedSeed) async throws {
    _ = try await seed.makeViewModel(repo: repo)

    fakeObservatory.clearAllCalls()
    try await yieldForSpuriousAsyncWork()

    _ = try fakeObservatory.expectCalls(methodName: "podcastSeriesDetail", count: 0)
  }

  @Test("many transient inits do not start observation until a single appear")
  func manyTransientInitsDoNotStartObservationUntilAppear() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/storm-init.rss"))
    await feedSession.respond(
      to: feedURL.rawValue,
      data: TestBundle.loadAsset(named: "hardfork_short", in: .feedRSS)
    )

    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(
          feedURL: feedURL,
          title: "Storm Init"
        ),
        unsavedEpisodes: [try Create.unsavedEpisode(title: "Storm Episode")]
      )
    )
    let displayedPodcast = DisplayedPodcast(savedSeries.podcast)

    fakeObservatory.clearAllCalls()

    var transientViewModels: [PodcastDetailViewModel] = []
    transientViewModels.reserveCapacity(8)
    for _ in 0..<8 {
      transientViewModels.append(PodcastDetailViewModel(podcast: displayedPodcast))
    }

    try await yieldForSpuriousAsyncWork()

    _ = try fakeObservatory.expectCalls(methodName: "podcastSeriesDetail", count: 0)

    let keeper = PodcastDetailViewModel(podcast: displayedPodcast)
    keeper.appear()

    try await Wait.until(
      { @MainActor in keeper.episodeList.allEntries.count >= 1 },
      { @MainActor in
        """
        Expected the kept model to hydrate after appear.
        entries: \(keeper.episodeList.allEntries.count)
        """
      }
    )

    _ = try fakeObservatory.expectCalls(methodName: "podcastSeriesDetail", count: 1)
    _ = transientViewModels
  }

  @Test("appear starts observation for a saved displayed podcast")
  func appearStartsObservationForSavedDisplayedPodcast() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/appear-observation.rss"))
    await feedSession.respond(
      to: feedURL.rawValue,
      data: TestBundle.loadAsset(named: "hardfork_short", in: .feedRSS)
    )

    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(
          feedURL: feedURL,
          title: "Appear Observation"
        ),
        unsavedEpisodes: [try Create.unsavedEpisode(title: "Episode 1")]
      )
    )
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))

    fakeObservatory.clearAllCalls()

    try await PodcastDetailTestHelpers.appear(viewModel)

    let entryCountAfterFirstAppear = viewModel.episodeList.allEntries.count
    let entryIDsAfterFirstAppear = viewModel.episodeList.allEntries.map(\.id)
    _ = try fakeObservatory.expectCalls(methodName: "podcastSeriesDetail", count: 1)

    // A second appear must not start another observatory subscription.
    viewModel.appear()
    try await yieldForSpuriousAsyncWork()

    _ = try fakeObservatory.expectCalls(methodName: "podcastSeriesDetail", count: 1)
    #expect(viewModel.episodeList.allEntries.count == entryCountAfterFirstAppear)
    #expect(viewModel.episodeList.allEntries.map(\.id) == entryIDsAfterFirstAppear)
  }

  @Test("subscribe after disappear does not restart observation")
  func subscribeAfterDisappearDoesNotRestartObservation() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/disappear-subscribe.rss"))
    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(feedURL: feedURL, title: "Disappear Subscribe"),
        unsavedEpisodes: [try Create.unsavedEpisode(title: "Episode 1")]
      )
    )
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))

    viewModel.appear()

    try await Wait.until(
      { @MainActor in viewModel.episodeList.allEntries.count >= 1 },
      { @MainActor in
        "Expected hydration before disappear; entries=\(viewModel.episodeList.allEntries.count)"
      }
    )

    fakeObservatory.clearAllCalls()
    viewModel.disappear()

    viewModel.subscribe()

    try await Wait.until(
      { @MainActor in
        let series = try await self.repo.storedSeries(savedSeries.id)
        return series?.podcast.subscribed == true
      },
      { @MainActor in
        let series = try await self.repo.storedSeries(savedSeries.id)
        return """
          Expected subscribe to finish after disappear.
          repo subscribed: \(series?.podcast.subscribed ?? false)
          """
      }
    )

    try await yieldForSpuriousAsyncWork()

    _ = try fakeObservatory.expectCalls(methodName: "podcastSeriesDetail", count: 0)
  }

  @Test("subscribe without appear does not start observation")
  func subscribeWithoutAppearDoesNotStartObservation() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/offscreen-subscribe.rss"))
    let unsavedSeries = UnsavedPodcastSeries(
      unsavedPodcast: try Create.unsavedPodcast(feedURL: feedURL, title: "Offscreen Subscribe"),
      unsavedEpisodes: [try Create.unsavedEpisode(title: "Episode 1")]
    )
    let viewModel = PodcastDetailViewModel(unsavedPodcastSeries: unsavedSeries)

    fakeObservatory.clearAllCalls()

    viewModel.subscribe()

    try await Wait.until(
      { @MainActor in viewModel.saved },
      { @MainActor in "Expected subscribe to persist series; saved=\(viewModel.saved)" }
    )

    try await yieldForSpuriousAsyncWork()

    _ = try fakeObservatory.expectCalls(methodName: "podcastSeriesDetail", count: 0)
  }

  @Test("disappear cancels observation after appear")
  func disappearCancelsObservationAfterAppear() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/disappear-observation.rss"))
    await feedSession.respond(
      to: feedURL.rawValue,
      data: TestBundle.loadAsset(named: "hardfork_short", in: .feedRSS)
    )

    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(
          feedURL: feedURL,
          title: "Disappear Observation"
        ),
        unsavedEpisodes: [try Create.unsavedEpisode(title: "Episode 1")]
      )
    )
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))

    viewModel.appear()

    try await Wait.until(
      { @MainActor in viewModel.episodeList.allEntries.count >= 1 },
      { @MainActor in
        "Expected hydration before disappear; entries=\(viewModel.episodeList.allEntries.count)"
      }
    )

    let entryCountBeforeDisappear = viewModel.episodeList.allEntries.count
    let titleBeforeDisappear = viewModel.podcast.title

    viewModel.disappear()

    _ = try await RecommendationHelpers.addEpisodes(to: savedSeries.podcast, count: 1)

    try await yieldForSpuriousAsyncWork()

    #expect(viewModel.episodeList.allEntries.count == entryCountBeforeDisappear)
    #expect(viewModel.podcast.title == titleBeforeDisappear)
  }

  @Test("subscribe off-screen then appear resyncs saved episode rows")
  func subscribeOffScreenThenAppearResyncsSavedEpisodeRows() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/resync-subscribe.rss"))
    let unsavedSeries = UnsavedPodcastSeries(
      unsavedPodcast: try Create.unsavedPodcast(feedURL: feedURL, title: "Resync Subscribe"),
      unsavedEpisodes: [try Create.unsavedEpisode(title: "Episode 1")]
    )
    let viewModel = PodcastDetailViewModel(unsavedPodcastSeries: unsavedSeries)

    #expect(viewModel.episodeList.allEntries.allSatisfy { $0.episodeID == nil })

    viewModel.subscribe()

    try await Wait.until(
      { @MainActor in viewModel.saved },
      { @MainActor in "Expected subscribe to persist series; saved=\(viewModel.saved)" }
    )

    #expect(viewModel.episodeList.allEntries.allSatisfy { $0.episodeID == nil })

    try await PodcastDetailTestHelpers.appear(viewModel)

    #expect(viewModel.episodeList.allEntries.allSatisfy { $0.episodeID != nil })
  }

  @Test("appear does not auto-refresh a saved series from RSS")
  func appearDoesNotAutoRefreshSavedSeries() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/no-auto-refresh.rss"))
    await feedSession.respond(
      to: feedURL.rawValue,
      data: TestBundle.loadAsset(named: "hardfork_short", in: .feedRSS)
    )

    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(feedURL: feedURL, title: "No Auto Refresh"),
        unsavedEpisodes: [try Create.unsavedEpisode(title: "Episode 1")]
      )
    )

    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))

    try await PodcastDetailTestHelpers.appear(viewModel)

    let requestsAfterAppear = await feedSession.requests.filter { $0 == feedURL.rawValue }.count
    #expect(requestsAfterAppear == 0)

    viewModel.disappear()
    try await PodcastDetailTestHelpers.appear(viewModel)

    let requestsAfterReappear = await feedSession.requests.filter { $0 == feedURL.rawValue }.count
    #expect(requestsAfterReappear == 0)
  }

  @Test("saved refresh reads its podcast by ID")
  func savedRefreshReadsPodcastByID() async throws {
    let data = TestBundle.loadAsset(named: "hardfork_short", in: .feedRSS)
    let feed = try await PodcastFeed.parse(
      data,
      from: FeedURL(URL.valid("https://example.com/lazy-manual-refresh.rss"))
    )
    let savedSeries = try await repo.insertSeries(feed.toUnsavedSeries())
    await feedSession.respond(to: savedSeries.podcast.feedURL.rawValue, data: data)

    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))
    try await PodcastDetailTestHelpers.appear(viewModel)

    let fakeRepo = Container.shared.fakeRepo()
    fakeRepo.clearAllCalls()

    await viewModel.refreshSeries()

    let podcastRead = try fakeRepo.expectCall(
      methodName: "podcast",
      parameters: Podcast.ID.self
    )
    #expect(podcastRead.parameters == savedSeries.id)
  }

  @Test("getOrCreatePodcastEpisode after disappear does not start observation")
  func getOrCreateAfterDisappearDoesNotStartObservation() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/get-or-create-offscreen.rss"))
    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(feedURL: feedURL, title: "Get Or Create"),
        unsavedEpisodes: [try Create.unsavedEpisode(title: "Episode 1")]
      )
    )
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))

    try await PodcastDetailTestHelpers.appear(viewModel)

    try await Wait.until(
      { @MainActor in viewModel.episodeList.allEntries.count >= 1 },
      { @MainActor in
        "Expected hydration before disappear; entries=\(viewModel.episodeList.allEntries.count)"
      }
    )

    fakeObservatory.clearAllCalls()
    viewModel.disappear()

    let listedEpisode = try #require(viewModel.episodeList.allEntries.first)
    _ = try await viewModel.getOrCreatePodcastEpisode(listedEpisode)

    try await yieldForSpuriousAsyncWork()

    _ = try fakeObservatory.expectCalls(methodName: "podcastSeriesDetail", count: 0)
  }

  @Test("post-deletion feed recovery skips when off-screen")
  func postDeletionFeedRecoverySkipsWhenOffScreen() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/deletion-offscreen.rss"))
    await feedSession.respond(
      to: feedURL.rawValue,
      data: TestBundle.loadAsset(named: "hardfork_short", in: .feedRSS)
    )

    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(feedURL: feedURL, title: "Deletion Offscreen"),
        unsavedEpisodes: [try Create.unsavedEpisode(title: "Episode 1")]
      )
    )
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))

    try await PodcastDetailTestHelpers.appear(viewModel)

    let requestsBeforeDisappear = await feedSession.requests.filter { $0 == feedURL.rawValue }.count

    viewModel.disappear()
    try await Container.shared.podcastDeleter().delete(savedSeries.id)

    try await yieldForSpuriousAsyncWork()

    let requestsAfterDeletion = await feedSession.requests.filter { $0 == feedURL.rawValue }.count
    #expect(requestsAfterDeletion == requestsBeforeDisappear)
  }

  @Test("reappear after off-screen delete reparses feed into unsaved detail")
  func reappearAfterOffScreenDeleteReparsesFeed() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/reappear-after-delete.rss"))
    await feedSession.respond(
      to: feedURL.rawValue,
      data: TestBundle.loadAsset(named: "hardfork_short", in: .feedRSS)
    )

    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(feedURL: feedURL, title: "Reappear After Delete"),
        unsavedEpisodes: [try Create.unsavedEpisode(title: "Episode 1")]
      )
    )
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))

    try await PodcastDetailTestHelpers.appear(viewModel)

    let requestsAfterFirstAppear = await feedSession.requests.filter { $0 == feedURL.rawValue }
      .count

    viewModel.disappear()
    try await Container.shared.podcastDeleter().delete(savedSeries.id)
    try await yieldForSpuriousAsyncWork()

    try await PodcastDetailTestHelpers.appear(viewModel)

    try await Wait.until(
      { @MainActor in
        viewModel.saved == false
          && viewModel.podcast.loaded != nil
          && viewModel.episodeList.allEntries.isEmpty == false
      },
      { @MainActor in
        """
        Expected reappear after off-screen delete to reparse into unsaved detail.
        saved: \(viewModel.saved)
        podcast: \(viewModel.podcast.toString)
        episode count: \(viewModel.episodeList.allEntries.count)
        """
      }
    )

    let requestsAfterReappear = await feedSession.requests.filter { $0 == feedURL.rawValue }.count
    #expect(requestsAfterReappear > requestsAfterFirstAppear)
  }

  @Test("recommendation sort off-screen does not start scoring")
  func recommendationSortOffScreenDoesNotStartScoring() async throws {
    let embeddable = RecommendationScoringTestHelpers.scoringEmbeddable()
    try await RecommendationScoringTestHelpers.primeEngine(with: embeddable)

    let (targetPodcast, candidateEpisodes) =
      try await RecommendationHelpers
      .createPodcastWithEpisodes(
        count: 4,
        podcastTitle: "Rec Sort Offscreen",
        podcastDescription: "Rec Sort Offscreen",
        episodeDescriptions: ["Episode 0", "Episode 1", "Episode 2", "Episode 3"]
      )
    try await RecommendationHelpers.embedEpisodes(candidateEpisodes, embeddable: embeddable)
    _ = try await RecommendationHelpers.startAndWaitForScores(for: candidateEpisodes)

    let targetIDs = Set(candidateEpisodes.map(\.id))
    try await RecommendationScoringTestHelpers.settleRecommendationEngine()
    fakeRecommendationRepo.clearAllCalls()

    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(targetPodcast))

    viewModel.currentSortMethod = .recommendationScore

    await RecommendationScoringTestHelpers.expectNoScopedEmbeddings(
      matching: targetIDs,
      regression: """
        regression: setting the recommendation sort off-screen started a scoring \
        pass. Scoring must only run on demand while the surface is on-screen.
        """
    )
  }

  @Test("overlapping appear does not double feed parse")
  func overlappingAppearDoesNotDoubleFeedParse() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/overlap-appear.rss"))
    let feedData = TestBundle.loadAsset(named: "hardfork_short", in: .feedRSS)
    let parseStarted = AsyncSemaphore(value: 0)
    let parseFinish = AsyncSemaphore(value: 0)
    await feedSession.respond(to: feedURL.rawValue) { _ in
      parseStarted.signal()
      try await parseFinish.waitUnlessCancelled()
      return (feedData, URL.response(feedURL.rawValue))
    }

    let viewModel = PodcastDetailViewModel(
      podcast: DisplayedPodcast(
        try Create.unsavedPodcast(feedURL: feedURL, title: "Overlap Appear")
      )
    )

    viewModel.appear()
    try await parseStarted.waitUnlessCancelled()
    viewModel.appear()

    parseFinish.signal()

    try await Wait.until(
      { @MainActor in !viewModel.episodeList.allEntries.isEmpty },
      { @MainActor in
        "Expected overlapping appear passes to finish feed hydration; entries=\(viewModel.episodeList.allEntries.count)"
      }
    )

    let parseCount = await feedSession.requests.filter { $0 == feedURL.rawValue }.count
    #expect(parseCount == 1)
  }

  @Test("saved displayed init with empty episodes does not populate episodeList")
  func savedDisplayedInitDoesNotPopulateEmptyEpisodeList() async throws {
    let savedPodcast = try await Create.podcast(title: "Empty Saved Init")
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedPodcast))

    #expect(viewModel.episodeList.allEntries.isEmpty)
  }

  @Test("stale on-screen deletion feed parse does not apply after reappear")
  func staleDeletionFeedParseDoesNotApplyAfterReappear() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/stale-deletion-parse.rss"))
    let feedData = TestBundle.loadAsset(named: "hardfork_short", in: .feedRSS)
    let parseStarted = AsyncSemaphore(value: 0)
    let parseFinish = AsyncSemaphore(value: 0)
    await feedSession.respond(to: feedURL.rawValue) { _ in
      parseStarted.signal()
      try await parseFinish.waitUnlessCancelled()
      return (feedData, URL.response(feedURL.rawValue))
    }

    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(feedURL: feedURL, title: "Stale Deletion Parse"),
        unsavedEpisodes: [try Create.unsavedEpisode(title: "Episode 1")]
      )
    )
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))

    try await PodcastDetailTestHelpers.appear(viewModel)
    try await Wait.until(
      { @MainActor in viewModel.episodeList.allEntries.count >= 1 },
      { @MainActor in "Expected hydration before deletion recovery" }
    )

    let requestsBeforeDelete = await feedSession.requests.filter { $0 == feedURL.rawValue }.count
    try await Container.shared.podcastDeleter().delete(savedSeries.id)
    try await parseStarted.waitUnlessCancelled()

    viewModel.disappear()
    viewModel.appear()
    parseFinish.signal()

    try await Wait.until(
      { @MainActor in
        viewModel.saved == false
          && viewModel.episodeList.allEntries.isEmpty == false
      },
      { @MainActor in
        """
        Expected reappear to own feed hydration after a stale deletion parse.
        saved: \(viewModel.saved)
        entries: \(viewModel.episodeList.allEntries.count)
        """
      }
    )

    let requestsAfterReappear = await feedSession.requests.filter { $0 == feedURL.rawValue }.count
    // The hung deletion-recovery parse may still hit the network once; reappear may
    // parse again. The regression guard is the hydrated unsaved detail above, not
    // request count alone.
    #expect(requestsAfterReappear >= requestsBeforeDelete + 1)
  }

  @Test("updateSettings after disappear persists off-screen")
  func updateSettingsAfterDisappearPersists() async throws {
    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(title: "Settings Offscreen"),
        unsavedEpisodes: [try Create.unsavedEpisode(title: "Episode 1")]
      )
    )
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))
    try await PodcastDetailTestHelpers.appear(viewModel)

    viewModel.disappear()
    var newSettings = viewModel.settings ?? .defaults
    newSettings.notifyNewEpisodes = true
    viewModel.updateSettings(newSettings)

    try await Wait.until(
      { @MainActor in
        let series = try await self.repo.storedSeries(savedSeries.id)
        return series?.podcast.notifyNewEpisodes == true
      },
      { @MainActor in
        let series = try await self.repo.storedSeries(savedSeries.id)
        return """
          Expected off-screen updateSettings to persist.
          notifyNewEpisodes: \(series?.podcast.notifyNewEpisodes ?? false)
          """
      }
    )
  }
}
