// Copyright Justin Bishop, 2027

import FactoryKit
import Foundation
import PodHavenData
public import Sentry

// Lets the app's tests reach what the package sends to Sentry.
public enum SentryHelpers {
  // Sends failed OPML imports and feedback to the started SDK, as production does.
  public static func useSDK() {
    // Resolving anything registers the test's own, which this then removes.
    _ = Container.shared.fakeSentrySDK()
    Container.shared.opmlDiagnosticCapture.reset(.context)
    Container.shared.submitSentryFeedback.reset(.context)
  }

  public static func captureFeedback(_ capture: @escaping (SentryFeedback) -> Void) {
    Container.shared.submitSentryFeedback.context(.test) {
      { feedback in
        capture(feedback)
        return .queued
      }
    }
  }

  // Reports a failure whatever was reported before it.
  public static func failOPMLImport() {
    Container.shared.opmlImportDiagnostics.reset(.scope)
    Container.shared.opmlImportDiagnostics()
      .parseFailed(TestError.simulatedFailure, data: Data("<opml".utf8), fileName: "broken.opml")
  }
}
