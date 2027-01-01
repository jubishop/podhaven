// Copyright Justin Bishop, 2027

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

@Suite("of ManualFeedEntryViewModel tests", .container)
@MainActor final class ManualFeedEntryViewModelTests {
  @DynamicInjected(\.navigation) private var navigation
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.fakePodcastFeedSession) private var feedSession

  @Test("submitting a new feed's URL subscribes to its podcast and opens it")
  func submittingNewFeedSubscribes() async throws {
    await SyntheticFeed.respond(feedSession, episodes: 2)

    #expect(await submit(SyntheticFeed.url(1)))

    let podcast = try await onlyPodcast()
    #expect(podcast.feedURL == FeedURL(SyntheticFeed.url(1)))
    #expect(podcast.subscribed)
    #expect(try await repo.storedSeries(podcast.id)?.episodes.count == 2)
    expectOpened(podcast)
  }

  @Test(
    "submitting the feed URL of a podcast in the library leaves it subscribed and opens it",
    arguments: [nil, Date(timeIntervalSince1970: 1_000_000)]
  )
  func submittingLibraryFeedSubscribes(subscriptionDate: Date?) async throws {
    let stored = try await Create.podcast(
      feedURL: FeedURL(SyntheticFeed.url(1)),
      subscriptionDate: subscriptionDate
    )

    #expect(await submit(SyntheticFeed.url(1)))

    let podcast = try await onlyPodcast()
    #expect(podcast.id == stored.id)
    #expect(podcast.subscribed)
    if let subscriptionDate { #expect(podcast.subscriptionDate == subscriptionDate) }
    expectOpened(podcast)
  }

  @Test("submitting a moved feed's old URL subscribes to the podcast the library holds")
  func submittingMovedFeedSubscribes() async throws {
    await SyntheticFeed.respond(feedSession, episodes: 1, moved: true)
    let stored = try await Create.podcast(feedURL: FeedURL(SyntheticFeed.movedURL(1)))

    #expect(await submit(SyntheticFeed.url(1)))

    let podcast = try await onlyPodcast()
    #expect(podcast.id == stored.id)
    #expect(podcast.subscribed)
    expectOpened(podcast)
  }

  // MARK: - Helpers

  private func submit(_ url: URL) async -> Bool {
    let viewModel = ManualFeedEntryViewModel()
    viewModel.urlText = url.absoluteString
    return await viewModel.submitURL()
  }

  private func onlyPodcast() async throws -> Podcast {
    let podcasts = try await repo.allPodcasts(AppDB.noOp)
    #expect(podcasts.count == 1)
    return try #require(podcasts.first)
  }

  private func expectOpened(_ podcast: Podcast) {
    #expect(navigation.currentTab == .podcasts)
    #expect(
      navigation.podcasts.path == [
        .podcastsViewType(.subscribed), .podcast(DisplayedPodcast(podcast)),
      ]
    )
  }
}
