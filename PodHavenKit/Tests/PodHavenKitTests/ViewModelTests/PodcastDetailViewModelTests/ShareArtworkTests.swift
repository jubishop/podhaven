// Copyright Justin Bishop, 2027

#if canImport(UIKit)
import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Semaphore
import Tagged
import Testing
import UIKit

@Suite("of PodcastDetailViewModel share-artwork tests", .container, .timeLimit(.minutes(5)))
@MainActor final class ShareArtworkTests {
  @DynamicInjected(\.fakeArtworkLoader) private var artworkLoader
  @DynamicInjected(\.fakePodcastFeedSession) private var feedSession
  @DynamicInjected(\.repo) private var repo

  @Test("init does not request share artwork before performAppear")
  func initDoesNotRequestShareArtwork() async throws {
    let imageURL = URL.valid("https://example.com/init-artwork-image.png")
    let loadCount = ThreadSafe(0)
    artworkLoader.respond(to: imageURL) {
      loadCount { $0 += 1 }
      return .solidColor(.blue)
    }
    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(
          feedURL: FeedURL(URL.valid("https://example.com/init-artwork.rss")),
          title: "Init Artwork",
          image: imageURL
        )
      )
    )

    // Kept alive through the assertion, as SwiftUI can keep a transient model, so that a task
    // started in init with `[weak self]` would still find it.
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))
    try await yieldForSpuriousAsyncWork()

    #expect(loadCount() == 0)
    _ = viewModel
  }

  @Test("disappear cancels an in-flight share-artwork load")
  func disappearCancelsInFlightShareArtworkLoad() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/disappear-artwork.rss"))
    let imageURL = try #require(URL(string: "https://example.com/disappear-artwork-image.png"))
    await feedSession.respond(
      to: feedURL.rawValue,
      data: TestBundle.loadAsset(named: "hardfork_short", in: .feedRSS)
    )
    let fetchStarted = AsyncSemaphore(value: 0)
    let fetchHang = AsyncSemaphore(value: 0)
    let cancelObserved = ThreadSafe(false)
    artworkLoader.respond(to: imageURL) {
      fetchStarted.signal()
      do {
        try await fetchHang.waitUnlessCancelled()
      } catch {
        cancelObserved(true)
        throw error
      }
      return .solidColor(.gray)
    }

    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(
          feedURL: feedURL,
          title: "Disappear Artwork",
          image: imageURL
        )
      )
    )
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))

    viewModel.appear()
    try await fetchStarted.waitUnlessCancelled()

    viewModel.disappear()

    try await Wait.until(
      { cancelObserved() },
      { "Expected disappear() to cancel the in-flight share-artwork load." }
    )
  }

  @Test("appear loads share artwork once, idempotent on repeat")
  func appearLoadsShareArtworkIdempotently() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/appear-artwork.rss"))
    let imageURL = try #require(URL(string: "https://example.com/appear-artwork-image.png"))
    await feedSession.respond(
      to: feedURL.rawValue,
      data: TestBundle.loadAsset(named: "hardfork_short", in: .feedRSS)
    )
    let loadCount = ThreadSafe(0)
    artworkLoader.respond(to: imageURL) {
      loadCount { $0 += 1 }
      return .solidColor(.red)
    }

    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(
          feedURL: feedURL,
          title: "Appear Artwork",
          image: imageURL
        )
      )
    )
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))

    viewModel.appear()

    try await Wait.until(
      { loadCount() >= 1 },
      { "Expected appear to load share artwork; loadCount=\(loadCount())" }
    )
    // loadCount increments when the fetch completes; yield so the appear task
    // can set loadedShareArtworkURL before a repeat appear is allowed to run.
    try await yieldForSpuriousAsyncWork()
    #expect(loadCount() == 1)

    // A second appear must short-circuit on the now-populated shareArtwork.
    viewModel.appear()
    try await yieldForSpuriousAsyncWork()

    #expect(loadCount() == 1)
  }

  @Test("appear-time transition does not cancel the in-flight share-artwork load")
  func appearTransitionDoesNotCancelShareArtworkLoad() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/appear-episodes-artwork.rss"))
    let imageURL = try #require(
      URL(string: "https://example.com/appear-episodes-artwork-image.png")
    )
    await feedSession.respond(
      to: feedURL.rawValue,
      data: TestBundle.loadAsset(named: "hardfork_short", in: .feedRSS)
    )
    let fetchStarted = AsyncSemaphore(value: 0)
    let fetchHang = AsyncSemaphore(value: 0)
    let cancelObserved = ThreadSafe(false)
    artworkLoader.respond(to: imageURL) {
      fetchStarted.signal()
      do {
        try await fetchHang.waitUnlessCancelled()
      } catch {
        cancelObserved(true)
        throw error
      }
      return .solidColor(.gray)
    }

    // init seeds `.saved(podcast)` with no episodes; the appear-time observation
    // transition swaps in the episode-bearing series and re-enters
    // loadShareArtworkIfNeeded() while the first artwork load is still in flight.
    // That re-entry must reuse the in-flight load, not cancel and restart it.
    let savedSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(
          feedURL: feedURL,
          title: "Appear Episodes Artwork",
          image: imageURL
        ),
        unsavedEpisodes: [try Create.unsavedEpisode(title: "Episode 1")]
      )
    )
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(savedSeries.podcast))

    viewModel.appear()
    try await fetchStarted.waitUnlessCancelled()

    try await Wait.until(
      { @MainActor in viewModel.episodeList.allEntries.count >= 1 },
      { @MainActor in
        """
        Expected the appear-time transition to hydrate episodes.
        entries: \(viewModel.episodeList.allEntries.count)
        """
      }
    )
    try await yieldForSpuriousAsyncWork()

    #expect(cancelObserved() == false)

    viewModel.disappear()
  }
}
#endif
