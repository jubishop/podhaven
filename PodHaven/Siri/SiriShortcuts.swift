// Copyright Justin Bishop, 2026

import AppIntents
import FactoryKit

// Phrases that name no podcast or episode. App Shortcuts don't need Siri AI, unlike the audio
// schema's actions.
struct SiriShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: PlayNextEpisodeIntent(),
      phrases: [
        "Play the next episode in \(.applicationName)",
        "Play the next podcast in \(.applicationName)",
        "Play next episode in \(.applicationName)",
        "Play next podcast in \(.applicationName)",
        "Skip to the next episode in \(.applicationName)",
        "Skip to the next podcast in \(.applicationName)",
      ],
      shortTitle: "Play Next Episode",
      systemImageName: "forward.end.fill"
    )
    AppShortcut(
      intent: ResumeEpisodeIntent(),
      phrases: [
        "Resume \(.applicationName)",
        "Resume my episode in \(.applicationName)",
        "Resume my podcast in \(.applicationName)",
        "Continue my episode in \(.applicationName)",
        "Continue my podcast in \(.applicationName)",
      ],
      shortTitle: "Resume Episode",
      systemImageName: "play.fill"
    )
  }
}

struct PlayNextEpisodeIntent: AudioPlaybackIntent {
  static let title: LocalizedStringResource = "Play Next Episode"
  static let description: IntentDescription =
    "Finishes the current episode, then plays the next one in Up Next."
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  func perform() async throws -> some IntentResult {
    let outcome = await Container.shared.siriPlayback().playNext()
    if let failure = PlayAudioFailure(outcome) { throw failure }
    return .result()
  }
}

struct ResumeEpisodeIntent: AudioPlaybackIntent {
  static let title: LocalizedStringResource = "Resume Episode"
  static let description: IntentDescription =
    "Plays the current episode, or the next one in Up Next when there is none."
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  func perform() async throws -> some IntentResult {
    let outcome = await Container.shared.siriPlayback().resume()
    if let failure = PlayAudioFailure(outcome) { throw failure }
    return .result()
  }
}
