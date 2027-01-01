// Copyright Justin Bishop, 2026

public import CoreMedia
public import Foundation

public protocol EpisodeFoundational: Identifiable, Sendable, Stringable where ID: Sendable {
  // MARK: - Core Properties

  var episodeID: Episode.ID? { get }
  var mediaGUID: MediaGUID { get }
  var title: String { get }
  var pubDate: Date { get }
  var duration: CMTime { get }

  // MARK: - User Properties

  var queueOrder: Int? { get }
  var cacheStatus: Episode.CacheStatus { get }
  var saveInCache: Bool { get }
  var hasTranscript: Bool { get }
  var currentTime: CMTime { get }
  var finishDate: Date? { get }
  var rating: EpisodeRating? { get }

  // MARK: - Computed Properties

  var isSaved: Bool { get }
  var queued: Bool { get }
  var started: Bool { get }
  var finished: Bool { get }
}

// MARK: - Default Implementations

extension EpisodeFoundational {
  public var isSaved: Bool { episodeID != nil }
  public var queued: Bool { queueOrder != nil }
  public var started: Bool { currentTime.seconds > 0 }
  public var finished: Bool { finishDate != nil }
  public var isCandidate: Bool { rating == nil && !queued && !started && !finished }

  // Discovery candidacy: `isCandidate` plus the on-deck exclusion. Used by the
  // search pipeline's DB pre-filter and as the live re-gate for saved rows
  // backing visible discovery picks.
  public func isDiscoveryCandidate(excludingOnDeck onDeckID: Episode.ID?) -> Bool {
    if let onDeckID, episodeID == onDeckID { return false }
    return isCandidate
  }

  // MARK: - Stringable

  public var toString: String { "[\(id)] - (\(mediaGUID)) - \(title)" }
}
