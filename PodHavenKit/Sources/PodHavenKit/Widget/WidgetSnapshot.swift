// Copyright Justin Bishop, 2026

public import Foundation

public protocol WidgetSnapshotType: Codable, Sendable {
  static var currentSchemaVersion: Int { get }
  var schemaVersion: Int { get }
}

// MARK: - Now Playing

public struct NowPlayingSnapshot: WidgetSnapshotType {
  public static let currentSchemaVersion = 1

  public struct NowPlaying: Codable, Sendable {
    public let episodeID: Int64
    public let episodeTitle: String
    public let podcastTitle: String
    public let pubDateTimestamp: Double
    public let durationSeconds: Double
    public let artworkBase64: String?

    public init(
      episodeID: Int64,
      episodeTitle: String,
      podcastTitle: String,
      pubDateTimestamp: Double,
      durationSeconds: Double,
      artworkBase64: String?
    ) {
      self.episodeID = episodeID
      self.episodeTitle = episodeTitle
      self.podcastTitle = podcastTitle
      self.pubDateTimestamp = pubDateTimestamp
      self.durationSeconds = durationSeconds
      self.artworkBase64 = artworkBase64
    }
  }

  public let schemaVersion: Int
  public let nowPlaying: NowPlaying?
  public let updatedAt: Date

  public init(schemaVersion: Int, nowPlaying: NowPlaying?, updatedAt: Date) {
    self.schemaVersion = schemaVersion
    self.nowPlaying = nowPlaying
    self.updatedAt = updatedAt
  }
}

// MARK: - Queue

public struct QueueSnapshot: WidgetSnapshotType {
  public static let currentSchemaVersion = 1

  public struct QueueItem: Codable, Sendable {
    public let episodeID: Int64
    public let episodeTitle: String
    public let pubDateTimestamp: Double
    public let durationSeconds: Double
    public let artworkURL: String?

    public init(
      episodeID: Int64,
      episodeTitle: String,
      pubDateTimestamp: Double,
      durationSeconds: Double,
      artworkURL: String?
    ) {
      self.episodeID = episodeID
      self.episodeTitle = episodeTitle
      self.pubDateTimestamp = pubDateTimestamp
      self.durationSeconds = durationSeconds
      self.artworkURL = artworkURL
    }
  }

  public let schemaVersion: Int
  public let queue: [QueueItem]
  public let queueTotalCount: Int
  // Inline artwork dictionary keyed by image URL string → base64.
  // Deduplicates artwork when multiple episodes share a podcast image.
  public let artwork: [String: String]
  public let updatedAt: Date

  public init(
    schemaVersion: Int,
    queue: [QueueItem],
    queueTotalCount: Int,
    artwork: [String: String],
    updatedAt: Date
  ) {
    self.schemaVersion = schemaVersion
    self.queue = queue
    self.queueTotalCount = queueTotalCount
    self.artwork = artwork
    self.updatedAt = updatedAt
  }
}
