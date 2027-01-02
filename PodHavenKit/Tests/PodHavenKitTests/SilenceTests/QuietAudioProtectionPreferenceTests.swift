// Copyright Justin Bishop, 2026

import FactoryKit
import PodHavenData
import PodHavenKitTesting
import Tagged
import Testing

@Suite("Quiet audio protection preferences", .container)
struct QuietAudioProtectionPreferenceTests {
  @Test("all independent precedence combinations and persisted defaults")
  func preferences() async throws {
    let settings = Container.shared.userSettings()
    #expect(settings.quietAudioProtection == .high)
    #expect(PodcastSettings.defaults.quietAudioProtection == nil)
    settings.$quietAudioProtection.new(.medium)
    Container.shared.userSettings.reset(.scope)
    #expect(Container.shared.userSettings().quietAudioProtection == .medium)
    let choices: [QuietAudioProtection?] =
      [nil] + QuietAudioProtection.allCases.map { Optional($0) }
    for global in QuietAudioProtection.allCases {
      for podcast in choices {
        for temporary in choices {
          #expect(
            QuietAudioProtection.resolve(temporary: temporary, podcast: podcast, global: global)
              == (temporary ?? podcast ?? global)
          )
        }
      }
    }
    let episode = try await Create.podcastEpisode()
    var preferences = episode.podcast.settings
    for protection in choices {
      preferences.quietAudioProtection = protection
      preferences.silenceMode = .balanced
      try await Container.shared.repo().updatePodcastSettings(episode.podcast.id, preferences)
      let updated = try #require(try await Container.shared.repo().podcastEpisode(episode.id))
      #expect(updated.podcast.quietAudioProtection == protection)
      #expect(OnDeck(from: updated).quietAudioProtection == protection)
      #expect(updated.podcast.silenceMode == .balanced)
    }
  }
}
