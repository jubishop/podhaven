// Copyright Justin Bishop, 2025

import Foundation
import PodHavenData

@testable import PodHaven

enum TestError: Error {
  case assetLoadFailure(PodcastEpisode)
  case unexpectedCallCount(expected: Int, actual: Int, type: String)
  case unexpectedCall(type: String, calls: [String])
  case notificationAuthorizationFailed
  case simulatedFailure
  case unconfiguredRequest(URL)
}
