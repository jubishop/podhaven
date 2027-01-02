// Copyright Justin Bishop, 2026

public import Foundation
public import GRDB
public import Tagged

// Narrow projection of `Episode` carrying only the columns scoring math
// reads, so `RecommendationRepo`'s scoring fetches skip heavy payload columns
// such as description, transcript, playbackCoverage, and image.
public struct CandidateEpisode:
  Sendable,
  Identifiable,
  Equatable,
  FetchableRecord,
  TableRecord
{
  public static let databaseTableName: String = Episode.databaseTableName
  public static let podcast = belongsTo(Podcast.self)
  public static var databaseSelection: [any SQLSelectable] {
    [
      Episode.Columns.id,
      Episode.Columns.podcastId,
      Episode.Columns.pubDate,
    ]
  }

  public let id: Episode.ID
  public let podcastID: Podcast.ID
  public let pubDate: Date

  public init(id: Episode.ID, podcastID: Podcast.ID, pubDate: Date) {
    self.id = id
    self.podcastID = podcastID
    self.pubDate = pubDate
  }

  public init(row: Row) throws {
    self.id = row[Episode.Columns.id]
    self.podcastID = row[Episode.Columns.podcastId]
    self.pubDate = row[Episode.Columns.pubDate]
  }
}
