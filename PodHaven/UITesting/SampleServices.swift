// Copyright Justin Bishop, 2026

#if DEBUG
import Foundation
import PodHavenData
import UserNotifications

// Speech models that never finish downloading, so every Simulator offers transcription and one that a
// UI test starts stays at its beginning.
struct SampleSpeechModels: SpeechModelManaging {
  func supportedLocaleIdentifiers() async -> Set<String> {
    [TranscriptionAvailability.locale.identifier(.bcp47)]
  }

  func installedLocaleIdentifiers() async -> Set<String> { [] }

  func installModel(for locale: Locale) async throws {
    for await _ in AsyncStream<Never>.makeStream().stream {}
    try Task.checkCancellation()
  }
}

// Notifications that the user has turned off, so no prompt covers the app.
struct SampleNotificationCenter: NotifyingCenter {
  func add(_ request: UNNotificationRequest) async throws {}
  func authorizationStatus() async -> UNAuthorizationStatus { .denied }
  func deliveredIdentifiers() async -> Set<String> { [] }
  func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { false }
}
#endif
