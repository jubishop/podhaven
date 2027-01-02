// Copyright Justin Bishop, 2026

import FactoryKit
public import Foundation
public import PodHavenData
public import Tagged
import Testing

public enum SearchRecommendationCollectorTestHelpers {
  public static var session: FakeDataFetchable {
    Container.shared.fakePodcastFeedSession()
  }
  public static var fakeSleeper: FakeSleeper {
    Container.shared.fakeSleeper()
  }

  public static func makeUnsavedRow(
    feedURL: FeedURL,
    iTunesID: ITunesPodcastID
  ) throws -> PodcastWithEpisodeMetadata<ListedPodcast> {
    let unsaved = try Create.unsavedPodcast(
      feedURL: feedURL,
      iTunesID: iTunesID,
      title: "Discovery Source",
      description: "Discovery Source"
    )
    return PodcastWithEpisodeMetadata(
      podcast: ListedPodcast(unsavedSearchResult: unsaved),
      episodeCount: 1,
      mostRecentEpisodeDate: Date()
    )
  }

  // Three orthogonal signal vectors give the centroid a measurable
  // direction. Candidate text defaults to Signal-0 (above the 0.5 floor);
  // "Below Floor" text is explicitly anti-aligned.
  public static func makeScriptedEmbeddable() -> ScriptedEmbeddable {
    ScriptedEmbeddable { text in
      if text.contains("Below Floor") { return [-1, 0, 0] }
      if text.contains("of Signal") {
        if text.contains("Episode 0") { return [1, 0, 0] }
        if text.contains("Episode 1") { return [0, 1, 0] }
        return [0, 0, 1]
      }
      return [1, 0, 0]
    }
  }

  public static func primeEngine(embeddable: ScriptedEmbeddable) async throws {
    Container.shared.useEmbeddable(embeddable)

    // Whitening on 3 signal episodes / dim-3 vectors produces NaN principal
    // components; Focused mode skips PCA entirely.
    Container.shared.userSettings().$recommendationDeconeMode.new(.focused)

    let (_, signals) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      podcastTitle: "Signal",
      ratings: [.loved, .liked, .liked]
    )
    try await RecommendationHelpers.embedEpisodes(signals, embeddable: embeddable)

    let localEngine = Container.shared.recommendationEngine()
    localEngine.start()
    try await RecommendationHelpers.untilAdvancing(
      { @Sendable in localEngine.hasScoringContext },
      { @Sendable in "Expected scoring context to land" }
    )
  }

  public static func respondWithFeed(at feedURL: FeedURL, title: String, episodes: Int) async {
    // "Pick" so candidate titles don't collide with the scripted
    // embeddable's per-signal-episode rules.
    let eps = (0..<episodes)
      .map { i in
        (
          "ep-\(i)-\(feedURL.absoluteString.hashValue)",
          "\(title) Pick \(i)",
          Date(timeIntervalSince1970: 1_700_000_000 + TimeInterval(i * 86_400))
        )
      }
    await session.respond(
      to: feedURL.rawValue,
      data: rssXML(title: title, feedURL: feedURL, episodes: eps)
    )
  }

  // Drives the collector to scored picks for the given feeds and returns a
  // view model projecting them.
  @MainActor public static func makeViewModelWithPicks(
    feeds: [(feedURL: FeedURL, iTunesID: ITunesPodcastID, episodes: Int)]
  ) async throws -> SearchDiscoveryListViewModel {
    let collector = SearchRecommendationCollector()
    try await primeEngine(embeddable: makeScriptedEmbeddable())

    for feed in feeds {
      await respondWithFeed(at: feed.feedURL, title: "Discovery", episodes: feed.episodes)
    }

    let source = SearchRecommendationCollector.Source.trending(.init(genreID: nil, title: "Top"))
    collector.setActiveSource(source)
    collector.recordSourcePodcasts(
      source: source,
      podcasts: try feeds.map { try makeUnsavedRow(feedURL: $0.feedURL, iTunesID: $0.iTunesID) }
    )
    try await advanceStableSourceDebounce()

    let expectedPicks = feeds.reduce(0) { $0 + $1.episodes }
    try await Wait.until(
      { @MainActor in collector.picks(for: source).count == expectedPicks },
      { @MainActor in
        "Expected \(expectedPicks) picks, got \(collector.picks(for: source).count)"
      }
    )

    return SearchDiscoveryListViewModel(collector: collector, source: source)
  }

  public static func advanceStableSourceDebounce() async throws {
    try await fakeSleeper.waitForSleepRequests(
      for: SearchRecommendationCollector.stableSourceDebounce
    )
    await fakeSleeper.advanceTime(by: SearchRecommendationCollector.stableSourceDebounce)
  }

  public static func rssXML(
    title: String,
    feedURL: FeedURL,
    episodes: [(guid: String, title: String, pubDate: Date)]
  ) -> Data {
    let pubDateFormatter = DateFormatter()
    pubDateFormatter.locale = Locale(identifier: "en_US_POSIX")
    pubDateFormatter.timeZone = TimeZone(identifier: "GMT")
    pubDateFormatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"

    let items =
      episodes.map { entry -> String in
        """
        <item>
          <guid isPermaLink="false">\(entry.guid)</guid>
          <title>\(entry.title)</title>
          <pubDate>\(pubDateFormatter.string(from: entry.pubDate))</pubDate>
          <enclosure url="https://example.com/audio/\(entry.guid).mp3" type="audio/mpeg" length="0" />
          <description>\(entry.title) description</description>
        </item>
        """
      }
      .joined(separator: "\n")

    let xml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
        <channel>
          <title>\(title)</title>
          <link>\(feedURL.absoluteString)</link>
          <description>\(title) description</description>
          <itunes:image href="https://example.com/image.png" />
          \(items)
        </channel>
      </rss>
      """
    return Data(xml.utf8)
  }
}
