// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Intents
import MediaIntents
import PodHavenData
import PodHavenKitTesting
import Testing
import UIKit

@testable import PodHaven

@Suite("of the routes Siri can take to PodHaven", .container, .timeLimit(.minutes(5)))
@MainActor struct SiriRoutesTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private var diagnostics: SiriRequestDiagnostics { Container.shared.siriRequestDiagnostics() }
  private var reports: [[String: String]] { Container.shared.fakeSentrySDK().siriRequests }

  private func freeze(at date: Date) {
    Container.shared.fakeDate().freeze(at: date)
  }

  private func builtMetadata() throws -> [String: Any] {
    let url = try #require(
      Bundle.main.url(
        forResource: "extract",
        withExtension: "actionsdata",
        subdirectory: "Metadata.appintents"
      )
    )
    return try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    )
  }

  // Siri ignores one half without the other, and the build warns about neither.
  @Test("the built app offers Siri both an audio search and a way to play what it finds")
  func builtAudioIntents() throws {
    let metadata = try builtMetadata()
    let actions = try #require(metadata["actions"] as? [String: [String: Any]])
    let queries = try #require(metadata["queries"] as? [String: [String: Any]])
    let playAudio = try #require(
      actions.values.first { action in
        let schemas = action["assistantDefinedSchemas"] as? [[String: Any]] ?? []
        return schemas.contains { $0["publicIdentifier"] as? String == "audio.playAudio" }
      }
    )
    // Zero lets it run on a locked phone.
    #expect(playAudio["isAuthPolExplicit"] as? Bool == true)
    #expect(playAudio["authenticationPolicy"] as? Int == 0)

    let search = try #require(
      queries.values.first {
        String(describing: $0["inputValueType"]).contains("MediaIntents.AudioSearch")
      }
    )
    let found = String(describing: search["resultValueType"])
    for entity in ["PodcastShowEntity", "PodcastEpisodeEntity"] {
      #expect(found.contains(entity))
      #expect(String(describing: playAudio["parameters"]).contains(entity))
    }
  }

  @Test(
    "the built app offers Siri fixed phrases for the next episode and for resuming",
    arguments: ["PlayNextEpisodeIntent", "ResumeEpisodeIntent"]
  )
  func builtPhrases(action: String) throws {
    let metadata = try builtMetadata()
    let actions = try #require(metadata["actions"] as? [String: [String: Any]])
    // Zero lets it run on a locked phone.
    #expect(actions[action]?["isAuthPolExplicit"] as? Bool == true)
    #expect(actions[action]?["authenticationPolicy"] as? Int == 0)

    let shortcuts = try #require(metadata["autoShortcuts"] as? [[String: Any]])
    let shortcut = try #require(shortcuts.first { $0["actionIdentifier"] as? String == action })
    let templates = try #require(shortcut["phraseTemplates"] as? [[String: Any]])
    let phrases = templates.compactMap { $0["key"] as? String }
    #expect(phrases.count > 1)
    // Siri ignores a phrase without the app's name.
    #expect(phrases.allSatisfy { $0.contains("${applicationName}") })
    for word in ["episode", "podcast"] {
      #expect(phrases.contains { $0.contains(word) })
    }
  }

  @Test("a request that plays reaches Sentry without naming what was asked for or played")
  func successReport() async throws {
    Container.shared.appDB().startSiriCatalog(Container.shared.siriCatalogFile())
    _ = try await Container.shared.repo()
      .insertSeries(
        UnsavedPodcastSeries(
          unsavedPodcast: try Create.unsavedPodcast(title: "Private show"),
          unsavedEpisodes: [try Create.unsavedEpisode(title: "Private episode")]
        )
      )
    let intent = SiriTestIntent.named("Private episode", type: .podcastEpisode)
    let delegate: any UIApplicationDelegate = AppDelegate()
    let handler = try #require(
      delegate.application?(UIApplication.shared, handlerFor: intent)
        as? any INPlayMediaIntentHandling
    )
    let reported = AsyncLatch<Void>()
    let onCapture: @Sendable (LogCapture.Captured) -> Void = {
      if $0.message.hasPrefix("siriRequest ") { reported.open() }
    }
    try await LogCapture.withSink(onCapture: onCapture) { _ in
      let code = await withCheckedContinuation { continuation in
        handler.handle(intent: intent) { continuation.resume(returning: $0.code) }
      }
      #expect(code == .success)
      try await reported.wait()
    }
    let records = Container.shared.fakeSentrySDK().logger.records
      .filter { $0.body.hasPrefix("siriRequest ") }
    try #require(records.count == 1)
    #expect(records[0].severity == "info")
    #expect(records[0].body.contains(" outcome=played matches=1 "))
    #expect(!String(describing: records[0]).localizedCaseInsensitiveContains("private"))
  }

  @Test("a search that finds nothing is reported, and so is one Siri takes no further")
  func searches() async throws {
    _ = try await AudioSearchQuery().values(for: AudioSearch(criteria: .searchQuery("missing")))
    _ = try await AudioSearchQuery().values(for: AudioSearch(criteria: .searchQuery("?")))
    await diagnostics.sendEarlierRequests()
    #expect(Set(reports.map { $0["outcome"] }) == ["noMatch", "needsName"])
    #expect(reports.first { $0["outcome"] == "noMatch" }?["matches"] == "0")

    diagnostics.searched(diagnostics.beginSearch(), matches: 2)
    await diagnostics.sendEarlierRequests()
    #expect(reports.count == 2)
    diagnostics.searched(diagnostics.beginSearch(), matches: 1)
    await diagnostics.sendEarlierRequests()
    #expect(reports.count == 3)
    #expect(reports.last?["outcome"] == "abandoned")
    #expect(reports.last?["matches"] == "2")
  }

  @Test("a fixed phrase has a route of its own, and isn't what an audio search led to")
  func fixedPhrases() async throws {
    freeze(at: now)
    diagnostics.searched(diagnostics.beginSearch(), matches: 1)
    freeze(at: now.addingTimeInterval(1))
    await #expect(throws: PlayAudioFailure.nothingToPlay) {
      _ = try await PlayNextEpisodeIntent().perform()
    }
    await diagnostics.sendEarlierRequests()
    #expect(reports.count == 1)
    let record = try #require(reports.first)
    #expect(record["route"] == "appShortcut")
    #expect(record["outcome"] == "nothingToPlay")
    #expect(record["matches"] == "unknown")
    #expect(record["otherRoute"] == "appIntents")

    freeze(at: now.addingTimeInterval(2))
    let playback = diagnostics.beginPlayback(.appIntents)
    diagnostics.finish(playback, .played)
    await diagnostics.sendEarlierRequests()
    #expect(reports.last?["matches"] == "1")
    #expect(reports.last?["otherRoute"] == "appShortcut")

    freeze(at: now.addingTimeInterval(30))
    await #expect(throws: PlayAudioFailure.nothingToPlay) {
      _ = try await AudioSearchQuery().values(for: AudioSearch(criteria: .unspecified))
    }
    await diagnostics.sendEarlierRequests()
    #expect(reports.last?["route"] == "appIntents")
    #expect(reports.last?["outcome"] == "nothingToPlay")
    #expect(reports.last?["matches"] == "0")
  }
}
