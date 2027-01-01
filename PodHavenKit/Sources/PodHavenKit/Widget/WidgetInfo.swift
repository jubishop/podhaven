// Copyright Justin Bishop, 2026

import FactoryKit
public import Foundation

public struct WidgetExtensionAcknowledgment: Codable, Equatable, Sendable {
  public let buildNumber: String
  public let initializedAt: Date
  public let latestTimelineRequestAt: Date?
}

public struct WidgetExtensionTimelineRequestAcknowledgment: Equatable, Sendable {
  public let buildNumber: String
  public let timelineRequestAt: Date
}

public enum WidgetDeepLink: Equatable, Sendable {
  case nowPlaying
  case nowPlayingEpisode
  case queue
  case queueEpisode(Int64)

  public static let host = "widget"
  private static let nowPlayingPath = "now-playing"
  private static let episodePath = "episode"
  private static let queuePath = "queue"

  public init?(url: URL) {
    guard url.host == Self.host else { return nil }
    let pathComponents = url.pathComponents.filter { $0 != "/" }
    let subpath = pathComponents.dropFirst().first
    switch pathComponents.first {
    case Self.nowPlayingPath:
      self = subpath == Self.episodePath ? .nowPlayingEpisode : .nowPlaying
    case Self.queuePath:
      if let subpath, let episodeID = Int64(subpath) {
        self = .queueEpisode(episodeID)
      } else {
        self = .queue
      }
    default:
      return nil
    }
  }

  public var url: URL {
    var components = URLComponents()
    components.scheme = "podhaven"
    components.host = Self.host
    components.path = "/" + pathComponents.joined(separator: "/")
    guard let url = components.url else { Assert.fatal("Failed to build widget deep link \(self)") }
    return url
  }

  private var pathComponents: [String] {
    switch self {
    case .nowPlaying: [Self.nowPlayingPath]
    case .nowPlayingEpisode: [Self.nowPlayingPath, Self.episodePath]
    case .queue: [Self.queuePath]
    case .queueEpisode(let episodeID): [Self.queuePath, String(episodeID)]
    }
  }
}

public enum WidgetInfo {
  private static let extensionAcknowledgmentWrite = ThreadSafe(())

  // MARK: - Widget Kinds

  public static let nowPlayingKind = "NowPlayingWidget"
  public static let queueKind = "QueueWidget"
  public static let nowPlayingQueueKind = "NowPlayingQueueWidget"
  public static let lockScreenNowPlayingKind = "LockScreenNowPlayingWidget"
  public static let playPauseControlKind = "PlayPauseControl"
  public static let skipForwardControlKind = "SkipForwardControl"
  public static let skipBackwardControlKind = "SkipBackwardControl"

  public static let timelineKinds: Set<String> = [
    nowPlayingKind,
    queueKind,
    nowPlayingQueueKind,
    lockScreenNowPlayingKind,
  ]

  // MARK: - Data Storage

  private static var containerURL: URL {
    let fileManager = Container.shared.fileManager()
    guard
      let containerURL = fileManager.containerURL(
        forSecurityApplicationGroupIdentifier: AppInfo.appGroupID
      )
    else {
      Assert.fatal("App group container not found for \(AppInfo.appGroupID)")
    }
    return containerURL
  }

  public static var nowPlayingSnapshotURL: URL {
    containerURL.appendingPathComponent("widget-now-playing.json")
  }

  public static var queueSnapshotURL: URL {
    containerURL.appendingPathComponent("widget-queue.json")
  }

  public static var logFileURL: URL {
    containerURL.appendingPathComponent("widget-log.ndjson")
  }

  public static let logMaxFileSizeBytes = 600_000
  public static let logTargetFileSizeBytes = 450_000

  public static let recentLogMaxFileSizeBytes = 32 * 1024
  public static let recentLogTargetFileSizeBytes = recentLogMaxFileSizeBytes * 3 / 4

  public static var recentLogFileURL: URL {
    containerURL.appendingPathComponent("recent-widget-log.ndjson")
  }

  public static var extensionAcknowledgmentURL: URL {
    containerURL.appendingPathComponent("widget-extension-acknowledgment.json")
  }

  public static func recordExtensionInitialization() throws -> WidgetExtensionAcknowledgment {
    try extensionAcknowledgmentWrite { _ in
      let buildNumber = AppInfo.buildNumber
      let latestTimelineRequestAt: Date?
      if let existing = try readExtensionAcknowledgment(), existing.buildNumber == buildNumber {
        latestTimelineRequestAt = existing.latestTimelineRequestAt
      } else {
        latestTimelineRequestAt = nil
      }
      let acknowledgment = WidgetExtensionAcknowledgment(
        buildNumber: buildNumber,
        initializedAt: Container.shared.dateProvider().now,
        latestTimelineRequestAt: latestTimelineRequestAt
      )
      try writeExtensionAcknowledgment(acknowledgment)
      return acknowledgment
    }
  }

  public static func recordExtensionTimelineRequest() throws
    -> WidgetExtensionTimelineRequestAcknowledgment
  {
    try extensionAcknowledgmentWrite { _ in
      let buildNumber = AppInfo.buildNumber
      let timelineRequestAt = Container.shared.dateProvider().now
      let initializedAt: Date
      if let existing = try readExtensionAcknowledgment(), existing.buildNumber == buildNumber {
        initializedAt = existing.initializedAt
      } else {
        initializedAt = timelineRequestAt
      }
      let acknowledgment = WidgetExtensionAcknowledgment(
        buildNumber: buildNumber,
        initializedAt: initializedAt,
        latestTimelineRequestAt: timelineRequestAt
      )
      try writeExtensionAcknowledgment(acknowledgment)
      return WidgetExtensionTimelineRequestAcknowledgment(
        buildNumber: buildNumber,
        timelineRequestAt: timelineRequestAt
      )
    }
  }

  public static func readExtensionAcknowledgment() throws -> WidgetExtensionAcknowledgment? {
    let fileManager = Container.shared.fileManager()
    guard fileManager.fileExists(at: extensionAcknowledgmentURL) else { return nil }
    let data = try fileManager.readDataSynchronously(from: extensionAcknowledgmentURL)
    return try JSONDecoder().decode(WidgetExtensionAcknowledgment.self, from: data)
  }

  private static func writeExtensionAcknowledgment(
    _ acknowledgment: WidgetExtensionAcknowledgment
  ) throws {
    let data = try JSONEncoder().encode(acknowledgment)
    try Container.shared.fileManager()
      .writeDataSynchronously(
        data,
        to: extensionAcknowledgmentURL
      )
  }
}
