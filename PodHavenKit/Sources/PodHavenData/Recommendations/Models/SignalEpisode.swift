// Copyright Justin Bishop, 2026

public import Foundation
public import GRDB
import PodHavenKit
public import Tagged

// `databaseSelection` is intentionally narrow: filtering on
// `Episode.hasRatingSignal` against this projection caps GRDB's tracked
// region to the rating columns, so playback-path UPDATEs (currentTime,
// playbackCoverage, lastPlayedDate) can't fire any observation built on it.
public struct SignalEpisode:
  Sendable,
  Identifiable,
  Equatable,
  FetchableRecord,
  TableRecord
{
  public static let databaseTableName: String = Episode.databaseTableName
  public static var databaseSelection: [any SQLSelectable] {
    [
      Episode.Columns.id,
      Episode.Columns.podcastId,
      Episode.Columns.rating,
      Episode.Columns.ratingDate,
    ]
  }

  public let id: Episode.ID
  public let podcastID: Podcast.ID
  public let rating: EpisodeRating
  public let ratingDate: Date?

  public init(row: Row) throws {
    self.id = row[Episode.Columns.id]
    self.podcastID = row[Episode.Columns.podcastId]
    guard let rating = row[Episode.Columns.rating] as EpisodeRating? else {
      Assert.fatal("SignalEpisode requires Episode.hasRatingSignal filter; row had nil rating")
    }
    if rating == .notInterested {
      Assert.fatal(
        "SignalEpisode requires Episode.hasRatingSignal filter; row had notInterested rating"
      )
    }
    self.rating = rating
    self.ratingDate = row[Episode.Columns.ratingDate]
  }
}
