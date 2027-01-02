// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
public import PodHavenData

public struct WireBackgroundExecutions: Decodable {
  public struct Launch: Decodable {
    public let sessionID: String
    public let appBuild: String
    public let gitCommitHash: String
    public let processStart: String?
    public let lastActivity: String
    public let droppedExecutions: Int?
    public let executions: [Execution]
  }

  public struct Execution: Decodable, Equatable {
    public let name: String
    public let kind: String
    public let heldAtExit: Int
    public let expirations: Int
    public let lastBegan: String?
    public let lastExpired: String?
    public let lastEnded: String?

    public init(
      name: String,
      kind: String,
      heldAtExit: Int,
      expirations: Int,
      lastBegan: String?,
      lastExpired: String?,
      lastEnded: String?
    ) {
      self.name = name
      self.kind = kind
      self.heldAtExit = heldAtExit
      self.expirations = expirations
      self.lastBegan = lastBegan
      self.lastExpired = lastExpired
      self.lastEnded = lastEnded
    }
  }

  public let coverage: String
  public let retainedLaunches: Int?
  public let unreadableLaunches: Int?
  public let oldestRetainedLaunch: String?
  public let launchesInPeriod: Int?
  public let launchesWithExecutions: Int?
  public let launches: [Launch]?

  public init(_ context: [String: Any]) throws {
    self = try JSONDecoder()
      .decode(Self.self, from: JSONSerialization.data(withJSONObject: context))
  }

  public func execution(named name: String) -> Execution? {
    launches?.first?.executions.first { $0.name == name }
  }
}

extension LaunchTimeline {
  // A later launch's view of the earlier launches' background executions. The
  // current launch keeps its timeline, so it goes on recording into its own file.
  public static func laterLaunchExecutions() throws -> WireBackgroundExecutions {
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
