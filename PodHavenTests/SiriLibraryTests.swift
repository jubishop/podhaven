// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

@Suite("of Siri library matching", .container)
struct SiriLibraryTests {
  private var library: SiriLibrary { Container.shared.siriLibrary() }

  @discardableResult
  private func insert(_ podcast: String, _ episodes: [String]) async throws -> PodcastSeries {
    try await Container.shared.repo()
      .insertSeries(
        UnsavedPodcastSeries(
          unsavedPodcast: try Create.unsavedPodcast(title: podcast),
          unsavedEpisodes: try episodes.enumerated()
            .map {
              try Create.unsavedEpisode(
                title: $0.element,
                pubDate: Date(timeIntervalSince1970: Double($0.offset))
              )
            }
        )
      )
  }

  @Test(
    "a name finds what the extension's catalog finds",
    arguments: [
      "Morning", "morning news", "the morning", "News", "Don't Panic", "dont panic", "don t panic",
      "Café Society", "cafe society", "CAFE", "episode 12", "12", "Rock & Roll", "rock and roll",
      "rock roll", "東京", "Über", "uber", "nothing like this", "morn", "society café",
    ]
  )
  func catalogParity(name: String) async throws {
    let series = [
      try await insert("Morning News", ["The Morning", "Morning news", "Episode 12: Rock & Roll"]),
      try await insert("The Morning", ["Don't Panic", "Café Society", "Part 12"]),
      try await insert("Café Society", ["Über alles", "東京 stories", "Good morning, news fans"]),
    ]
    let catalog = SiriCatalog(
      podcasts: series.map { series in
        SiriCatalog.Podcast(
          id: series.podcast.id.rawValue,
          feed: series.podcast.feedURL.absoluteString,
          title: series.podcast.title,
          episodes: series.episodes.map {
            SiriCatalog.Episode(id: $0.id.rawValue, guid: $0.guid.rawValue, title: $0.title)
          }
        )
      }
    )
    var podcasts: Set<Int64> = []
    var episodes: Set<Int64> = []
    do {
      for entry in try catalog.matches(SiriTestIntent.named(name)) {
        switch entry.identity.kind {
        case .podcast: podcasts.insert(entry.identity.id)
        case .episode: episodes.insert(entry.identity.id)
        }
      }
    } catch SiriMediaFailure.noMatch {}

    let matches = try await library.matches(named: name)
    #expect(Set(matches.podcasts.map(\.id.rawValue)) == podcasts)
    #expect(Set(matches.episodes.map(\.id.rawValue)) == episodes)
    #expect(matches.count == podcasts.count + episodes.count)
  }

  @Test("podcasts come first, then the newest episodes, up to the limit")
  func order() async throws {
    let titles = Array(repeating: "Signal", count: SiriLibrary.listLimit + 5)
    let series = try await insert("Signal", titles)
    let matches = try await library.matches(named: "signal")
    #expect(matches.count == titles.count + 1)
    #expect(matches.podcasts.map(\.id) == [series.podcast.id])
    let newest = series.episodes.sorted { $0.pubDate > $1.pubDate }.map(\.id)
    #expect(matches.episodes.map(\.id) == Array(newest.prefix(SiriLibrary.listLimit - 1)))
    #expect(matches.episodes.allSatisfy { $0.podcast.title == "Signal" })
  }

  @Test("one kind of media can be matched alone")
  func kinds() async throws {
    let series = try await insert("Signal", ["Signal"])
    let podcasts = try await library.matches(named: "Signal", kind: .podcast)
    #expect(podcasts.podcasts.map(\.id) == [series.podcast.id])
    #expect(podcasts.episodes.isEmpty)
    let episodes = try await library.matches(named: "Signal", kind: .episode)
    #expect(episodes.podcasts.isEmpty)
    #expect(episodes.episodes.map(\.id) == series.episodes.map(\.id))
  }

  @Test("a request with no name asks for one", arguments: ["", " ", "?!"])
  func noName(name: String) async throws {
    await #expect {
      try await library.matches(named: name)
    } throws: { error in
      guard case SiriMediaFailure.needsName = error else { return false }
      return true
    }
  }
}
