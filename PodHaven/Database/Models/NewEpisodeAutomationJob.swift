// Copyright Justin Bishop, 2026

import Foundation
import GRDB

// One thing a podcast's settings ask for that hasn't been done yet for a new episode.
struct NewEpisodeAutomationJob:
  Codable,
  FetchableRecord,
  Hashable,
  PersistableRecord,
  Sendable,
  TableRecord
{
  enum Kind: String, CaseIterable, Codable, DatabaseValueConvertible, Sendable {
    case transcription
    case cache
    // Last, since only it waits for artwork and for iOS to report the notification permission.
    case notification

    func isRequested(by podcast: Podcast) -> Bool {
      guard podcast.subscribed else { return false }

      switch self {
      case .transcription: return podcast.alwaysTranscribeNewEpisodes
      case .cache: return podcast.cacheAllEpisodes != .never
      case .notification: return podcast.notifyNewEpisodes
      }
    }
  }

  static let databaseTableName = "newEpisodeAutomationJob"

  let episodeId: Episode.ID
  let kind: Kind

  enum Columns {
    static let episodeId = Column("episodeId")
    static let kind = Column("kind")
  }
}
