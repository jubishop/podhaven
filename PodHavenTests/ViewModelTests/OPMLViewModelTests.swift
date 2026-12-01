// Copyright Justin Bishop, 2025

import FactoryKit
import FactoryTesting
import Foundation
import Semaphore
import Testing

@testable import PodHaven

@Suite("of OPMLViewModel tests", .container, .timeLimit(.minutes(5)))
@MainActor class OPMLViewModelTests {
  @DynamicInjected(\.alert) private var alert
  @DynamicInjected(\.fileManager) private var fileManager
  @DynamicInjected(\.opmlViewModel) private var opmlViewModel
  @DynamicInjected(\.podcastFeedSession) private var podcastFeedSession
  @DynamicInjected(\.refreshManager) private var refreshManager
  @DynamicInjected(\.repo) private var repo

  var feedSession: FakeDataFetchable { podcastFeedSession as! FakeDataFetchable }
  var fakeFileManager: FakeFileManager { fileManager as! FakeFileManager }

  // MARK: - Tests

  @Test("opening OPML lists its feeds without subscribing to or fetching any")
  func openingOPMLListsFeedsForReview() async throws {
    let libraryFeedURL = URL(string: "https://api.substack.com/feed/podcast/10845.rss")!
    let librarySeries = try await insertPodcastSeries(
      feedURL: libraryFeedURL,
      assetName: "lenny",
      subscribed: false
    )
    let newFeedURL = URL(string: "https://feeds.simplecast.com/l2i9YnTd")!
    let opmlURL = createTestOPMLURL()
    try await writeOPMLFile(
      to: opmlURL,
      feeds: [
        (title: "Lenny's Podcast", url: libraryFeedURL.absoluteString),
        (title: "Hard Fork", url: newFeedURL.absoluteString),
      ]
    )
    await setupValidFeedResponse(to: newFeedURL, assetName: "hardfork_short")

    let opmlFile = try await reviewOPML(from: opmlURL)

    #expect(opmlFile.waiting.map(\.text) == ["Lenny's Podcast", "Hard Fork"])
    #expect(opmlFile.finished.isEmpty)
    #expect(await feedSession.requests.isEmpty)
    #expect(try await repo.allPodcasts(AppDB.noOp).count == 1)
    #expect(try await repo.podcast(librarySeries.id)?.subscribed == false)

    await opmlViewModel.importFeeds()

    #expect(opmlFile.phase == .importing)
    try await verifyOPMLFileState(totalCount: 2, finished: 2, failed: 0)
    #expect(await feedSession.requests == [newFeedURL])
    try await verifyPodcastsInRepo(
      expectedCount: 2,
      feedURLs: [libraryFeedURL.absoluteString, newFeedURL.absoluteString]
    )
  }

  @Test("cancelling an OPML review subscribes to and fetches nothing")
  func cancellingOPMLReviewImportsNothing() async throws {
    let libraryFeedURL = URL(string: "https://api.substack.com/feed/podcast/10845.rss")!
    let librarySeries = try await insertPodcastSeries(
      feedURL: libraryFeedURL,
      assetName: "lenny",
      subscribed: false
    )
    let newFeedURL = URL(string: "https://feeds.simplecast.com/l2i9YnTd")!
    let opmlURL = createTestOPMLURL()
    try await writeOPMLFile(
      to: opmlURL,
      feeds: [
        (title: "Lenny's Podcast", url: libraryFeedURL.absoluteString),
        (title: "Hard Fork", url: newFeedURL.absoluteString),
      ]
    )
    await setupValidFeedResponse(to: newFeedURL, assetName: "hardfork_short")

    try await reviewOPML(from: opmlURL)
    opmlViewModel.stopDownloading()
    try await Wait.until(
      { @MainActor in self.opmlViewModel.opmlFile == nil },
      { "Cancelling the review did not dismiss its sheet" }
    )
    await opmlViewModel.importFeeds()

    #expect(await feedSession.requests.isEmpty)
    #expect(try await repo.allPodcasts(AppDB.noOp).count == 1)
    #expect(try await repo.podcast(librarySeries.id)?.subscribed == false)
  }

  @Test("stopping an OPML import before its first download subscribes to and fetches nothing")
  func stoppingOPMLImportBeforeDownloadsImportsNothing() async throws {
    let libraryFeedURL = URL(string: "https://api.substack.com/feed/podcast/10845.rss")!
    let librarySeries = try await insertPodcastSeries(
      feedURL: libraryFeedURL,
      assetName: "lenny",
      subscribed: false
    )
    let newFeedURL = URL(string: "https://feeds.simplecast.com/l2i9YnTd")!
    let opmlURL = createTestOPMLURL()
    try await writeOPMLFile(
      to: opmlURL,
      feeds: [
        (title: "Lenny's Podcast", url: libraryFeedURL.absoluteString),
        (title: "Hard Fork", url: newFeedURL.absoluteString),
      ]
    )
    await setupValidFeedResponse(to: newFeedURL, assetName: "hardfork_short")

    let opmlFile = try await reviewOPML(from: opmlURL)
    withObservationTracking {
      _ = opmlFile.phase
    } onChange: { [opmlViewModel] in
      MainActor.assumeIsolated { opmlViewModel.stopDownloading() }
    }
    await opmlViewModel.importFeeds()
    try await Wait.until(
      { @MainActor in self.opmlViewModel.opmlFile == nil },
      { "Stopping the import did not dismiss its sheet" }
    )

    #expect(await feedSession.requests.isEmpty)
    #expect(try await repo.allPodcasts(AppDB.noOp).count == 1)
    #expect(try await repo.podcast(librarySeries.id)?.subscribed == false)
  }

  @Test("importing OPML with all valid feeds")
  func importOPMLWithValidFeeds() async throws {
    // Setup: Create OPML with 3 valid feeds
    let feed1URL = URL(string: "https://api.substack.com/feed/podcast/10845.rss")!
    let feed2URL = URL(string: "https://feeds.simplecast.com/l2i9YnTd")!
    let feed3URL = URL(string: "https://www.marketplace.org/feed/podcast/marketplace")!

    let opmlURL = createTestOPMLURL()
    try await writeOPMLFile(
      to: opmlURL,
      feeds: [
        (title: "Lenny's Podcast", url: feed1URL.absoluteString),
        (title: "Hard Fork", url: feed2URL.absoluteString),
        (title: "Marketplace", url: feed3URL.absoluteString),
      ]
    )

    await setupValidFeedResponse(to: feed1URL, assetName: "lenny")
    await setupValidFeedResponse(to: feed2URL, assetName: "hardfork_short")
    await setupValidFeedResponse(to: feed3URL, assetName: "marketplace")

    // Verify initial state
    #expect(try await repo.allPodcasts(AppDB.noOp).isEmpty)
    #expect(opmlViewModel.opmlFile == nil)

    // Execute and wait for completion
    _ = try await importOPML(from: opmlURL)
    try await waitForAllComplete()

    // Verify OPMLFile state
    try await verifyOPMLFileState(
      title: "Test OPML Subscriptions",
      totalCount: 3,
      waiting: 0,
      downloading: 0,
      finished: 3,
      failed: 0
    )

    // Verify podcasts were saved to repo
    try await verifyPodcastsInRepo(
      expectedCount: 3,
      feedURLs: [
        feed1URL.absoluteString,
        feed2URL.absoluteString,
        feed3URL.absoluteString,
      ]
    )
  }

  @Test("importing OPML with some malformed feeds")
  func importOPMLWithMalformedFeeds() async throws {
    // Setup: Create OPML with 4 feeds, 2 valid and 2 malformed
    let validFeed1URL = URL(string: "https://api.substack.com/feed/podcast/10845.rss")!
    let malformedFeed1URL = URL(string: "https://feeds.invalid.com/malformed1")!
    let validFeed2URL = URL(string: "https://feeds.simplecast.com/l2i9YnTd")!
    let malformedFeed2URL = URL(string: "https://feeds.invalid.com/malformed2")!

    let opmlURL = createTestOPMLURL()
    try await writeOPMLFile(
      to: opmlURL,
      feeds: [
        (title: "Lenny's Podcast", url: validFeed1URL.absoluteString),
        (title: "Malformed Feed 1", url: malformedFeed1URL.absoluteString),
        (title: "Hard Fork", url: validFeed2URL.absoluteString),
        (title: "Malformed Feed 2", url: malformedFeed2URL.absoluteString),
      ]
    )

    await setupValidFeedResponse(to: validFeed1URL, assetName: "lenny")
    await setupValidFeedResponse(to: validFeed2URL, assetName: "hardfork_short")
    await setupMalformedFeedResponse(to: malformedFeed1URL)
    await setupMalformedFeedResponse(to: malformedFeed2URL)

    // Verify initial state
    #expect(try await repo.allPodcasts(AppDB.noOp).isEmpty)

    // Execute and wait for completion
    try await importOPML(from: opmlURL)
    try await waitForAllComplete()

    // Verify final state: 2 finished, 2 failed
    try await verifyOPMLFileState(
      totalCount: 4,
      finished: 2,
      failed: 2
    )

    // Verify only valid podcasts were saved to repo
    try await verifyPodcastsInRepo(
      expectedCount: 2,
      feedURLs: [
        validFeed1URL.absoluteString,
        validFeed2URL.absoluteString,
      ]
    )
  }

  @Test("importing OPML with URLNotFound errors")
  func importOPMLWithURLNotFoundErrors() async throws {
    // Setup: Create OPML with 3 feeds, 1 valid and 2 with 404 errors
    let validFeedURL = URL(string: "https://api.substack.com/feed/podcast/10845.rss")!
    let notFoundFeed1URL = URL(string: "https://feeds.invalid.com/notfound1")!
    let notFoundFeed2URL = URL(string: "https://feeds.invalid.com/notfound2")!

    let opmlURL = createTestOPMLURL()
    try await writeOPMLFile(
      to: opmlURL,
      feeds: [
        (title: "Lenny's Podcast", url: validFeedURL.absoluteString),
        (title: "Not Found Feed 1", url: notFoundFeed1URL.absoluteString),
        (title: "Not Found Feed 2", url: notFoundFeed2URL.absoluteString),
      ]
    )

    await setupValidFeedResponse(to: validFeedURL, assetName: "lenny")
    await setupNotFoundFeedResponse(to: notFoundFeed1URL)
    await setupNotFoundFeedResponse(to: notFoundFeed2URL)

    // Verify initial state
    #expect(try await repo.allPodcasts(AppDB.noOp).isEmpty)

    // Execute and wait for completion
    try await importOPML(from: opmlURL)
    try await waitForAllComplete()

    // Verify final state: 1 finished, 2 failed
    try await verifyOPMLFileState(
      totalCount: 3,
      finished: 1,
      failed: 2
    )

    // Verify only valid podcast was saved to repo
    try await verifyPodcastsInRepo(
      expectedCount: 1,
      feedURLs: [validFeedURL.absoluteString]
    )
  }

  @Test("importing OPML with empty feed URLs imports the valid feeds")
  func importOPMLWithEmptyFeedURLs() async throws {
    let feed1URL = URL(string: "https://api.substack.com/feed/podcast/10845.rss")!
    let feed2URL = URL(string: "https://feeds.simplecast.com/l2i9YnTd")!

    let opmlURL = createTestOPMLURL()
    try await writeOPMLFile(
      to: opmlURL,
      feeds: [
        (title: "Lenny's Podcast", url: feed1URL.absoluteString),
        (title: "Gone Podcast", url: ""),
        (title: "Hard Fork", url: feed2URL.absoluteString),
        (title: "Another Gone Podcast", url: ""),
        (title: "Blank Podcast", url: " "),
      ]
    )
    await setupValidFeedResponse(to: feed1URL, assetName: "lenny")
    await setupValidFeedResponse(to: feed2URL, assetName: "hardfork_short")

    let captured = try await LogCapture.withSink { sink in
      try await importOPML(from: opmlURL)
      try await waitForAllComplete()
      return sink.captured()
    }

    try await verifyOPMLFileState(totalCount: 2, finished: 2, failed: 0)
    #expect(try await waitForOPMLFile().skippedCount == 3)
    try await verifyPodcastsInRepo(
      expectedCount: 2,
      feedURLs: [feed1URL.absoluteString, feed2URL.absoluteString]
    )
    #expect(alert.config == nil)

    let skipLogs = captured.filter { $0.message.contains("feed URL") }
    #expect(skipLogs.count == 1)
    #expect(skipLogs.first?.message.contains("skipped 3 outlines") == true)
  }

  @Test("importing OPML logs feed failures below the Sentry warning level with one summary")
  func importOPMLSummarizesFeedFailures() async throws {
    let validFeedURL = URL(string: "https://api.substack.com/feed/podcast/10845.rss")!
    let notFoundFeed1URL = URL(string: "https://feeds.invalid.com/notfound1")!
    let notFoundFeed2URL = URL(string: "https://feeds.invalid.com/notfound2")!

    let opmlURL = createTestOPMLURL()
    try await writeOPMLFile(
      to: opmlURL,
      feeds: [
        (title: "Lenny's Podcast", url: validFeedURL.absoluteString),
        (title: "Not Found Feed 1", url: notFoundFeed1URL.absoluteString),
        (title: "Not Found Feed 2", url: notFoundFeed2URL.absoluteString),
      ]
    )
    await setupValidFeedResponse(to: validFeedURL, assetName: "lenny")
    await setupNotFoundFeedResponse(to: notFoundFeed1URL)
    await setupNotFoundFeedResponse(to: notFoundFeed2URL)

    let captured = try await LogCapture.withSink { sink in
      try await importOPML(from: opmlURL)
      try await waitForAllComplete()
      return sink.captured()
    }

    let feedFailures = captured.filter {
      $0.message.contains("failed to download/parse feed")
    }
    #expect(feedFailures.count == 2)
    #expect(feedFailures.allSatisfy { $0.level == .notice })
    let summaries = captured.filter {
      $0.level >= .warning && $0.message.contains("downloadOPMLFile")
    }
    #expect(summaries.count == 1)
    #expect(summaries.first?.message.contains("2 of 3 new feeds failed") == true)
  }

  @Test("importing OPML logs a summary instead of a line per feed or transition")
  func importOPMLLogsSummary() async throws {
    let feedCount = 50
    let opmlURL = createTestOPMLURL()
    try await fakeFileManager.writeData(SyntheticFeed.opml(feedCount: feedCount), to: opmlURL)
    await SyntheticFeed.respond(feedSession, episodes: 1)

    let captured = try await LogCapture.withSink { sink in
      try await importOPML(from: opmlURL)
      try await waitForAllComplete()
      return sink.captured()
    }

    try await verifyOPMLFileState(totalCount: feedCount, finished: feedCount, failed: 0)
    try await verifyPodcastsInRepo(expectedCount: feedCount)
    #expect(captured.count < 10, "\(captured.map { "\($0.file): \($0.message)" })")
    #expect(captured.allSatisfy { $0.message.count < 500 })
    let summaries = captured.filter { $0.message.contains("imported \(feedCount) of") }
    #expect(summaries.count == 1, "\(captured.map(\.message))")
  }

  @Test("importing OPML that resubscribes library podcasts logs a count, not a line per podcast")
  func importOPMLResubscribeLogsSummary() async throws {
    let podcastCount = 50
    for index in 0..<podcastCount {
      _ = try await Create.podcast(
        feedURL: FeedURL(SyntheticFeed.url(index)),
        title: SyntheticFeed.title(index)
      )
    }
    let opmlURL = createTestOPMLURL()
    try await fakeFileManager.writeData(
      SyntheticFeed.opml(feedCount: podcastCount),
      to: opmlURL
    )
    await SyntheticFeed.respond(feedSession, episodes: 1)

    let captured = try await LogCapture.withSink { sink in
      try await importOPML(from: opmlURL)
      try await waitForAllComplete()
      return sink.captured()
    }

    try await verifyOPMLFileState(totalCount: podcastCount, finished: podcastCount, failed: 0)
    try await verifyPodcastsInRepo(expectedCount: podcastCount)
    #expect(captured.count < 10, "\(captured.map { "\($0.file): \($0.message)" })")
    #expect(captured.allSatisfy { $0.message.count < 500 })
    let summaries = captured.filter { $0.message.contains("\(podcastCount) resubscribed") }
    #expect(summaries.count == 1, "\(captured.map(\.message))")
  }

  @Test("stopping an OPML import logs its cancelled feeds once as a count")
  func stopOPMLImportLogsCancelledCount() async throws {
    let feedCount = 60
    let opmlURL = createTestOPMLURL()
    try await fakeFileManager.writeData(SyntheticFeed.opml(feedCount: feedCount), to: opmlURL)
    let gated = ThreadSafe(true)
    let release = AsyncSemaphore(value: 0)
    await SyntheticFeed.respond(feedSession, episodes: 1) { _ in
      if gated() { try await release.waitUnlessCancelled() }
    }

    let captured = try await LogCapture.withSink { sink in
      let opmlFile = try await reviewOPML(from: opmlURL)
      let importTask = Task { await opmlViewModel.importFeeds() }
      try await Wait.until(
        { @MainActor in !opmlFile.downloading.isEmpty },
        { "No feed started downloading" }
      )
      opmlViewModel.stopDownloading()
      try await Wait.until(
        { @MainActor in self.opmlViewModel.opmlFile == nil },
        { "Stopping the import did not dismiss its sheet" }
      )
      gated(false)
      try await importTask.valueUnlessCancelled()
      #expect(opmlFile.inProgressCount == 0)
      #expect(opmlFile.totalCount == feedCount)
      return sink.captured()
    }

    let importedCount = try await repo.allPodcasts(AppDB.noOp).count
    let cancelledCount = feedCount - importedCount
    #expect(cancelledCount > 0)
    #expect(
      captured.filter { $0.message.contains("failed to download/parse feed") }.isEmpty,
      "\(captured.map(\.message))"
    )
    #expect(captured.count < 10, "\(captured.map { "\($0.file): \($0.message)" })")
    let summaries = captured.filter { $0.message.contains(", \(cancelledCount) cancelled") }
    #expect(summaries.count == 1, "\(captured.map(\.message))")
  }

  @Test("importing OPML leaves just-fetched feeds out of the next refresh")
  func importOPMLLeavesFetchedFeedsFresh() async throws {
    let feedCount = 3
    let opmlURL = createTestOPMLURL()
    try await fakeFileManager.writeData(SyntheticFeed.opml(feedCount: feedCount), to: opmlURL)
    await SyntheticFeed.respond(feedSession, episodes: 1)
    let neverFetched = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(
          feedURL: FeedURL(SyntheticFeed.url(feedCount)),
          subscriptionDate: Date()
        )
      )
    )

    try await importOPML(from: opmlURL)
    try await waitForAllComplete()
    try await verifyPodcastsInRepo(expectedCount: feedCount + 1)
    let importRequestCount = await feedSession.requests.count

    try await refreshManager.performRefresh(
      trigger: .scheduled,
      stalenessThreshold: .hours(1),
      filter: Podcast.subscribed
    )

    let refreshRequests = await feedSession.requests.dropFirst(importRequestCount)
    #expect(Array(refreshRequests) == [neverFetched.podcast.feedURL.rawValue])
  }

  @Test("importing OPML keeps waiting feeds in their OPML order")
  func importOPMLKeepsWaitingFeedsInOrder() async throws {
    let feedCount = 60
    let opmlURL = createTestOPMLURL()
    try await fakeFileManager.writeData(SyntheticFeed.opml(feedCount: feedCount), to: opmlURL)
    let release = AsyncSemaphore(value: 0)
    await SyntheticFeed.respond(feedSession, episodes: 1) { _ in
      try await release.waitUnlessCancelled()
    }

    let opmlFile = try await reviewOPML(from: opmlURL)
    Task { await opmlViewModel.importFeeds() }
    try await waitForInProgressCount(feedCount)
    try await Wait.until(
      { @MainActor in !opmlFile.downloading.isEmpty },
      { "No feed started downloading" }
    )

    let waitingIndices = try opmlFile.waiting.map { outline in
      try #require(SyntheticFeed.index(of: outline.feedURL.rawValue))
    }
    #expect(waitingIndices.count > 1)
    #expect(waitingIndices == waitingIndices.sorted())

    opmlViewModel.stopDownloading()
    try await Wait.until(
      { @MainActor in self.opmlViewModel.opmlFile == nil },
      { "Stopping the import did not dismiss its sheet" }
    )
  }

  @Test("importing OPML verifies progress tracking transitions")
  func importOPMLVerifiesProgressTracking() async throws {
    // Setup: Create OPML with 2 feeds
    let feed1URL = URL(string: "https://api.substack.com/feed/podcast/10845.rss")!
    let feed2URL = URL(string: "https://feeds.simplecast.com/l2i9YnTd")!

    let opmlURL = createTestOPMLURL()
    try await writeOPMLFile(
      to: opmlURL,
      feeds: [
        (title: "Lenny's Podcast", url: feed1URL.absoluteString),
        (title: "Hard Fork", url: feed2URL.absoluteString),
      ]
    )

    // Setup feed responses with controlled timing
    let feed1Data = PreviewBundle.loadAsset(named: "lenny", in: .FeedRSS)
    let feed1Semaphore = await feedSession.waitRespond(to: feed1URL, data: feed1Data)

    let feed2Data = PreviewBundle.loadAsset(named: "hardfork_short", in: .FeedRSS)
    let feed2Semaphore = await feedSession.waitRespond(to: feed2URL, data: feed2Data)

    // Execute
    let opmlFile = try await reviewOPML(from: opmlURL)
    Task { await opmlViewModel.importFeeds() }

    // Wait for both feeds to start downloading
    try await waitForDownloadingCount(2)

    // Verify no feeds are finished or failed yet
    try await verifyOPMLFileState(
      downloading: 2,
      finished: 0,
      failed: 0
    )

    // Release first feed and verify transition to finished
    feed1Semaphore.signal()
    try await waitForFinishedCount(1)

    // At this point we should have: 1 finished, potentially 1 waiting or downloading
    #expect(opmlFile.finished.count == 1)
    #expect(opmlFile.waiting.count + opmlFile.downloading.count == 1)

    // Release second feed and wait for completion
    feed2Semaphore.signal()
    try await waitForAllComplete()

    // Verify final state
    try await verifyOPMLFileState(
      waiting: 0,
      downloading: 0,
      finished: 2,
      failed: 0
    )

    // Verify podcasts were saved
    try await verifyPodcastsInRepo(expectedCount: 2)
  }

  @Test("importing OPML with already subscribed podcast")
  func importOPMLWithAlreadySubscribedPodcast() async throws {
    // Setup: Pre-populate database with one subscribed podcast
    let existingFeedURL = URL(string: "https://api.substack.com/feed/podcast/10845.rss")!
    try await insertPodcastSeries(
      feedURL: existingFeedURL,
      assetName: "lenny",
      subscribed: true
    )

    // Create OPML with the existing podcast and a new one
    let newFeedURL = URL(string: "https://feeds.simplecast.com/l2i9YnTd")!

    let opmlURL = createTestOPMLURL()
    try await writeOPMLFile(
      to: opmlURL,
      feeds: [
        (title: "Lenny's Podcast", url: existingFeedURL.absoluteString),
        (title: "Hard Fork", url: newFeedURL.absoluteString),
      ]
    )

    // Setup feed response for new podcast only
    await setupValidFeedResponse(to: newFeedURL, assetName: "hardfork_short")

    // Verify initial state: 1 podcast already exists
    #expect(try await repo.allPodcasts(AppDB.noOp).count == 1)

    // Execute and wait for completion
    try await importOPML(from: opmlURL)
    try await waitForAllComplete()

    // Verify final state: both podcasts are finished
    try await verifyOPMLFileState(
      finished: 2,
      failed: 0
    )

    // Verify podcasts in repo: should still be 2 total (1 existing + 1 new)
    try await verifyPodcastsInRepo(expectedCount: 2)
  }

  @Test("importing OPML with unsubscribed existing podcast")
  func importOPMLWithUnsubscribedExistingPodcast() async throws {
    // Setup: Pre-populate database with an unsubscribed podcast
    let existingFeedURL = URL(string: "https://api.substack.com/feed/podcast/10845.rss")!
    let existingSeries = try await insertPodcastSeries(
      feedURL: existingFeedURL,
      assetName: "lenny",
      subscribed: false
    )

    // Verify it's not subscribed
    let unsubscribedPodcast = try await repo.podcastSeries(existingSeries.id)!.podcast
    #expect(!unsubscribedPodcast.subscribed)

    // Create OPML with the existing podcast
    let opmlURL = createTestOPMLURL()
    try await writeOPMLFile(
      to: opmlURL,
      feeds: [(title: "Lenny's Podcast", url: existingFeedURL.absoluteString)]
    )

    // Execute and wait for completion
    try await importOPML(from: opmlURL)
    try await waitForAllComplete()

    // Verify the podcast is now marked as subscribed
    let subscribedPodcast = try await repo.podcastSeries(existingSeries.id)!.podcast
    #expect(subscribedPodcast.subscribed)

    // Verify it's marked as finished in OPML
    try await verifyOPMLFileState(
      finished: 1,
      failed: 0
    )
  }

  @Test("importing OPML subscribes library podcasts its feeds resolve to under other URLs")
  func importOPMLSubscribesLibraryPodcastsAtResolvedURLs() async throws {
    let unsubscribedSeries = try await insertPodcastSeries(
      feedURL: URL(string: "https://api.substack.com/feed/podcast/10845.rss")!,
      assetName: "lenny",
      subscribed: false
    )
    let subscribedSeries = try await insertPodcastSeries(
      feedURL: URL(string: "https://feeds.simplecast.com/l2i9YnTd")!,
      assetName: "hardfork_short",
      subscribed: true
    )
    let subscriptionDate = try #require(
      try await repo.podcast(subscribedSeries.id)?.subscriptionDate
    )

    let lennyAliasURL = URL(string: "https://podcasts.example.com/lenny")!
    let hardForkAliasURL = URL(string: "https://podcasts.example.com/hard-fork")!
    let opmlURL = createTestOPMLURL()
    try await writeOPMLFile(
      to: opmlURL,
      feeds: [
        (title: "Lenny's Podcast", url: lennyAliasURL.absoluteString),
        (title: "Hard Fork", url: hardForkAliasURL.absoluteString),
      ]
    )
    await setupValidFeedResponse(to: lennyAliasURL, assetName: "lenny")
    await setupValidFeedResponse(to: hardForkAliasURL, assetName: "hardfork_short")

    try await importOPML(from: opmlURL)
    try await waitForAllComplete()

    try await verifyOPMLFileState(totalCount: 2, finished: 2, failed: 0)
    try await verifyPodcastsInRepo(expectedCount: 2)
    #expect(try await repo.podcast(unsubscribedSeries.id)?.subscribed == true)
    #expect(try await repo.podcast(subscribedSeries.id)?.subscriptionDate == subscriptionDate)
  }

  @Test("importing OPML counts feeds that resolve to library podcasts in its summary")
  func importOPMLSummarizesFeedsResolvingToLibraryPodcasts() async throws {
    let feedCount = 50
    for index in 0..<feedCount {
      let podcastFeed = try await PodcastFeed.parse(
        SyntheticFeed.rss(index: index, episodes: 1, moved: true),
        from: FeedURL(SyntheticFeed.url(index))
      )
      try await repo.insertSeries(try podcastFeed.toUnsavedSeries())
    }
    let opmlURL = createTestOPMLURL()
    try await fakeFileManager.writeData(SyntheticFeed.opml(feedCount: feedCount), to: opmlURL)
    await SyntheticFeed.respond(feedSession, episodes: 1, moved: true)

    let captured = try await LogCapture.withSink { sink in
      try await importOPML(from: opmlURL)
      try await waitForAllComplete()
      return sink.captured()
    }

    try await verifyOPMLFileState(totalCount: feedCount, finished: feedCount, failed: 0)
    try await verifyPodcastsInRepo(
      expectedCount: feedCount,
      feedURLs: Set((0..<feedCount).map { SyntheticFeed.movedURL($0).absoluteString })
    )
    #expect(captured.count < 10, "\(captured.map { "\($0.file): \($0.message)" })")
    #expect(captured.allSatisfy { $0.message.count < 500 })
    let summaries = captured.filter {
      $0.message.contains(
        "imported 0 of \(feedCount) new feeds; \(feedCount) resolved to library podcasts"
      )
    }
    #expect(summaries.count == 1, "\(captured.map(\.message))")
  }

  // MARK: - Helpers

  func createTestOPML(
    title: String = "Test OPML Subscriptions",
    feeds: [(title: String, url: String)]
  ) -> Data {
    var outlines = ""
    for feed in feeds {
      outlines +=
        """
          <outline type="rss" text="\(feed.title)" title="\(feed.title)" xmlUrl="\(feed.url)"/>

        """
    }

    let opmlString = """
      <?xml version="1.0"?>
      <opml version="1.0">
      <head><title>\(title)</title></head>
      <body>
      \(outlines)</body>
      </opml>
      """

    return opmlString.data(using: .utf8)!
  }

  func createTestOPMLURL() -> URL {
    URL(string: "file:///test.opml")!
  }

  // MARK: - Setup Helpers

  func writeOPMLFile(
    to opmlURL: URL,
    feeds: [(title: String, url: String)],
    title: String = "Test OPML Subscriptions"
  ) async throws {
    let opmlData = createTestOPML(title: title, feeds: feeds)
    try await fakeFileManager.writeData(opmlData, to: opmlURL)
  }

  func setupValidFeedResponse(to feedURL: URL, assetName: String) async {
    let feedData = PreviewBundle.loadAsset(named: assetName, in: .FeedRSS)
    await feedSession.respond(to: feedURL, data: feedData)
  }

  func setupMalformedFeedResponse(to feedURL: URL) async {
    let malformedData = PreviewBundle.loadAsset(named: "game_informer_invalid", in: .FeedRSS)
    await feedSession.respond(to: feedURL, data: malformedData)
  }

  func setupNotFoundFeedResponse(to feedURL: URL) async {
    await feedSession.respond(
      to: feedURL,
      error: URLError(.resourceUnavailable)
    )
  }

  // MARK: - Import Helpers

  @discardableResult
  func importOPML(from url: URL) async throws -> OPMLFile {
    let opmlFile = try await reviewOPML(from: url)
    await opmlViewModel.importFeeds()
    return opmlFile
  }

  @discardableResult
  func reviewOPML(from url: URL) async throws -> OPMLFile {
    await opmlViewModel.importOPMLFromURL(url: url)
    let opmlFile = try #require(opmlViewModel.opmlFile)
    #expect(opmlFile.phase == .reviewing)
    return opmlFile
  }

  // MARK: - Wait Helpers

  @discardableResult
  func waitForOPMLFile() async throws -> OPMLFile {
    try await Wait.forValue {
      await self.opmlViewModel.opmlFile
    }
  }

  func waitForInProgressCount(_ expectedCount: Int) async throws {
    let opmlFile = try await waitForOPMLFile()
    try await Wait.until(
      { @MainActor in opmlFile.inProgressCount == expectedCount },
      { @MainActor in
        "Expected inProgressCount to be \(expectedCount), but got \(opmlFile.inProgressCount)"
      }
    )
  }

  func waitForAllComplete() async throws {
    try await waitForInProgressCount(0)
  }

  func waitForWaitingCount(_ expectedCount: Int) async throws {
    let opmlFile = try await waitForOPMLFile()
    try await Wait.until(
      { @MainActor in opmlFile.waiting.count == expectedCount },
      { @MainActor in
        "Expected waiting count to be \(expectedCount), but got \(opmlFile.waiting.count)"
      }
    )
  }

  func waitForDownloadingCount(_ expectedCount: Int) async throws {
    let opmlFile = try await waitForOPMLFile()
    try await Wait.until(
      { @MainActor in opmlFile.downloading.count == expectedCount },
      { @MainActor in
        "Expected downloading count to be \(expectedCount), but got \(opmlFile.downloading.count)"
      }
    )
  }

  func waitForFinishedCount(_ expectedCount: Int) async throws {
    let opmlFile = try await waitForOPMLFile()
    try await Wait.until(
      { @MainActor in opmlFile.finished.count == expectedCount },
      { @MainActor in
        "Expected finished count to be \(expectedCount), but got \(opmlFile.finished.count)"
      }
    )
  }

  func waitForFailedCount(_ expectedCount: Int) async throws {
    let opmlFile = try await waitForOPMLFile()
    try await Wait.until(
      { @MainActor in opmlFile.failed.count == expectedCount },
      { @MainActor in
        "Expected failed count to be \(expectedCount), but got \(opmlFile.failed.count)"
      }
    )
  }

  // MARK: - Verification Helpers

  func verifyOPMLFileState(
    title: String? = nil,
    totalCount: Int? = nil,
    waiting: Int? = nil,
    downloading: Int? = nil,
    finished: Int? = nil,
    failed: Int? = nil
  ) async throws {
    let opmlFile = try await waitForOPMLFile()

    if let title = title {
      #expect(opmlFile.title == title)
    }

    if let totalCount = totalCount {
      #expect(opmlFile.totalCount == totalCount)
    }

    if let waiting = waiting {
      #expect(opmlFile.waiting.count == waiting)
    }

    if let downloading = downloading {
      #expect(opmlFile.downloading.count == downloading)
    }

    if let finished = finished {
      #expect(opmlFile.finished.count == finished)
    }

    if let failed = failed {
      #expect(opmlFile.failed.count == failed)
    }
  }

  func verifyPodcastsInRepo(
    expectedCount: Int,
    allSubscribed: Bool = true,
    feedURLs: Set<String>? = nil
  ) async throws {
    let savedPodcasts = try await repo.allPodcasts(AppDB.noOp)
    #expect(savedPodcasts.count == expectedCount)

    if allSubscribed {
      #expect(savedPodcasts.allSatisfy { $0.subscribed })
    }

    if let feedURLs = feedURLs {
      let actualURLs = Set(savedPodcasts.map { $0.feedURL.absoluteString })
      #expect(actualURLs == feedURLs)
    }
  }

  // MARK: - Database Setup Helpers

  @discardableResult
  func insertPodcastSeries(
    feedURL: URL,
    assetName: String,
    subscribed: Bool = false
  ) async throws -> PodcastSeries {
    let feedData = PreviewBundle.loadAsset(named: assetName, in: .FeedRSS)
    let podcastFeed = try await PodcastFeed.parse(feedData, from: FeedURL(feedURL))

    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try podcastFeed.toUnsavedPodcast(),
        unsavedEpisodes: podcastFeed.toUnsavedEpisodes()
      )
    )

    if subscribed {
      try await repo.markSubscribed(series.id)
    }

    return series
  }

}
