// Copyright Justin Bishop, 2026

public import Foundation
public import GRDB
public import Tagged

// Lightweight podcast type for list views. Only decodes columns needed for
// list display, so .removeDuplicates() in Observatory filters out changes to
// detail-only columns like lastUpdate, defaultPlaybackRate, etc.
//
// `TableRecord` conformance against the Podcast table with `databaseSelection`
// set to just the listable columns means any GRDB query rooted in
// `ListablePodcast` (e.g. `ListablePodcast.all()`, or anything pulling
// `ListablePodcast.databaseSelection` into its select) gets the column
// narrowing automatically — callers don't have to remember to pass the
// columns explicitly.
public struct ListablePodcast: PodcastListable, FetchableRecord, TableRecord {
  public static let databaseTableName: String = Podcast.databaseTableName
  public static var databaseSelection: [any SQLSelectable] {
    [
      Podcast.Columns.id,
      Podcast.Columns.creationDate,
      Podcast.Columns.feedURL,
      Podcast.Columns.iTunesID,
      Podcast.Columns.image,
      Podcast.Columns.title,
      Podcast.Columns.subscriptionDate,
    ]
  }

  public let id: Podcast.ID
  public let creationDate: Date

  // MARK: - PodcastListable

  public var podcastID: Podcast.ID? { id }
  public let feedURL: FeedURL
  public let iTunesID: ITunesPodcastID?
  public let image: URL
  public let title: String
  public let subscriptionDate: Date?

  // MARK: - Stringable / Searchable

  public var toString: String { "(\(feedURL.toString)) - \(title)" }
  public var searchableString: String { title }

  // MARK: - FetchableRecord

  public init(row: Row) throws {
    id = row[Podcast.Columns.id]
    iTunesID = row[Podcast.Columns.iTunesID] as ITunesPodcastID?
    feedURL = row[Podcast.Columns.feedURL]
    title = row[Podcast.Columns.title]
    image = row[Podcast.Columns.image]
    subscriptionDate = row[Podcast.Columns.subscriptionDate]
    creationDate = row[Podcast.Columns.creationDate]
  }
}
