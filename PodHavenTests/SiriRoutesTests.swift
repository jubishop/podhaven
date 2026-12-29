// Copyright Justin Bishop, 2026

import FactoryKit
import FactoryTesting
import Foundation
import Intents
import Testing
import UIKit

@testable import PodHaven

@Suite("of the routes Siri can take to PodHaven", .container, .timeLimit(.minutes(5)))
@MainActor struct SiriRoutesTests {
  // Siri ignores one half without the other, and the build warns about neither.
  @Test("the built app offers Siri both an audio search and a way to play what it finds")
  func builtAudioIntents() throws {
    let url = try #require(
      Bundle.main.url(
        forResource: "extract",
        withExtension: "actionsdata",
        subdirectory: "Metadata.appintents"
      )
    )
    let metadata = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    )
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
}
