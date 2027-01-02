// Copyright Justin Bishop, 2026

import Foundation
public import GRDB

// One thing a podcast's settings ask for that hasn't been done yet for a new episode.
public struct NewEpisodeAutomationJob:
  Codable,
  FetchableRecord,
  Hashable,
  PersistableRecord,
  Sendable,
  TableRecord
{
  public enum Kind: String, CaseIterable, Codable, DatabaseValueConvertible, Sendable {
    case transcription
    case cache
    // Last, since only it waits for artwork and for iOS to report the notification permission.
    case notification

    public func isRequested(by podcast: Podcast) -> Bool {
      guard podcast.subscribed else { return false }

      switch self {
      case .transcription: return podcast.alwaysTranscribeNewEpisodes
      case .cache: return podcast.cacheAllEpisodes != .never
      case .notification: return podcast.notifyNewEpisodes
      }
    }
  }

  public static let databaseTableName = "newEpisodeAutomationJob"

  public let episodeId: Episode.ID
  public let kind: Kind

  public init(episodeId: Episode.ID, kind: Kind) {
    self.episodeId = episodeId
    self.kind = kind
  }

  public enum Columns {
    public static let episodeId = Column("episodeId")
    public static let kind = Column("kind")
  }
}
