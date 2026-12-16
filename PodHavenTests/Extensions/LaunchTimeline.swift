// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation

@testable import PodHaven

struct WireBackgroundExecutions: Decodable {
  struct Launch: Decodable {
    let sessionID: String
    let appBuild: String
    let gitCommitHash: String
    let processStart: String?
    let lastActivity: String
    let droppedExecutions: Int?
    let executions: [Execution]
  }

  struct Execution: Decodable, Equatable {
    let name: String
    let kind: String
    let heldAtExit: Int
    let expirations: Int
    let lastBegan: String?
    let lastExpired: String?
    let lastEnded: String?
  }

  let coverage: String
  let retainedLaunches: Int?
  let unreadableLaunches: Int?
  let oldestRetainedLaunch: String?
  let launchesInPeriod: Int?
  let launchesWithExecutions: Int?
  let launches: [Launch]?

  init(_ context: [String: Any]) throws {
    self = try JSONDecoder()
      .decode(Self.self, from: JSONSerialization.data(withJSONObject: context))
  }

  func execution(named name: String) -> Execution? {
    launches?.first?.executions.first { $0.name == name }
  }
}

extension LaunchTimeline {
  // A later launch's view of the earlier launches' background executions. The
  // current launch keeps its timeline, so it goes on recording into its own file.
  static func laterLaunchExecutions() throws -> WireBackgroundExecutions {
    let current = Container.shared.launchTimeline()
    Container.shared.launchProcess.register {
      LaunchProcess(pid: 1, start: Date.now.addingTimeInterval(86_400), prewarmed: false)
    }
    Container.shared.launchTimeline.reset()
    let later = Container.shared.launchTimeline()
    Container.shared.launchTimeline.register { current }
    return try WireBackgroundExecutions(
      later.backgroundExecutionContext(from: .distantPast, to: .distantFuture)
    )
  }
}
