// Copyright Justin Bishop, 2026

import Foundation
import Intents
import Logging
import PodHavenKit

final class IntentHandler: INExtension {
  private static let logging: Void = LoggingSystem.bootstrap(OSLogHandler.init)

  private static let journal: SiriResolutionJournal? = {
    guard let url = SiriAppGroupFile.extensionResolutions.url else { return nil }
    return SiriResolutionJournal(
      url: url,
      sessionID: UUID().uuidString,
      version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        ?? "unknown",
      build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
      commit: Bundle.main.object(forInfoDictionaryKey: "GitCommitHash") as? String ?? "unknown",
      process: "extension"
    )
  }()

  override func handler(for intent: INIntent) -> Any? {
    guard intent is INPlayMediaIntent else { return nil }
    _ = Self.logging
    return SiriMediaIntentHandler(
      catalog: {
        guard let url = SiriAppGroupFile.catalog.url else { throw SiriMediaFailure.unavailable }
        return try await SiriCatalogFile(url: url).read()
      },
      authorized: { INPreferences.siriAuthorizationStatus() == .authorized },
      diagnostic: { Self.journal?.record($0) }
    )
  }
}
