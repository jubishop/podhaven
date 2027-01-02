// Copyright Justin Bishop, 2026

public import CoreMedia
public import Foundation
public import GRDB
import PodHavenKit
public import Tagged

#if canImport(UIKit)
public import UIKit
#endif

public struct OnDeck: EpisodeListable, FetchableRecord, Identifiable {
  // MARK: - Episode Fields

  public let id: Episode.ID
  private let guid: GUID
  public let mediaURL: MediaURL
  public let title: String
  public let pubDate: Date
  public let duration: CMTime
  private let description: String?
  private let episodeImage: URL?
  public let finishDate: Date?
  public let queueOrder: Int?
  public let cacheStatus: Episode.CacheStatus
  public let saveInCache: Bool
  public let rating: EpisodeRating?
  public let tagIDs: Set<Tag.ID>
  public let hasEmbedding: Bool
  public let hasTranscript: Bool

  // MARK: - Podcast Fields

  public let podcastImage: URL
  public let podcastTitle: String
  public let feedURL: FeedURL
  public let silenceMode: SilenceMode?
  public let quietAudioProtection: QuietAudioProtection?
  public let defaultPlaybackRate: Double?

  // MARK: - In-Memory Fields

  #if canImport(UIKit)
  public var artwork: UIImage?
  #endif
  public var currentTime: CMTime
  public var maxPlaybackTime: CMTime

  // MARK: - FetchableRecord

  public init(row: Row) throws {
    id = row[Episode.Columns.id]
    guid = row[Episode.Columns.guid]
    mediaURL = row[Episode.Columns.mediaURL]
    title = row[Episode.Columns.title]
    pubDate = row[Episode.Columns.pubDate]
    duration = row[Episode.Columns.duration]
    description = row[Episode.Columns.description]
    episodeImage = row[Episode.Columns.image]
    finishDate = row[Episode.Columns.finishDate]
    queueOrder = row[Episode.Columns.queueOrder]
    saveInCache = row[Episode.Columns.saveInCache]
    rating = row[Episode.Columns.rating]
    hasEmbedding = row[EpisodeEmbedding.existsColumnName]
    hasTranscript = row[Episode.hasTranscriptColumnName]

    tagIDs = try EpisodeTag.decodeTagIDs(from: row)

    let cachedFilename: String? = row[Episode.Columns.cachedFilename]
    let downloading: Bool = row[Episode.Columns.downloading]
    if cachedFilename != nil {
      cacheStatus = .cached
    } else if downloading {
      cacheStatus = .caching
    } else {
      cacheStatus = .uncached
    }

    guard let podcastRow = row.scopes["podcast"] else {
      Assert.fatal("OnDeck requires podcast scope via including(required:)")
    }
    podcastImage = podcastRow[Podcast.Columns.image]
    podcastTitle = podcastRow[Podcast.Columns.title]
    feedURL = podcastRow[Podcast.Columns.feedURL]
    silenceMode = podcastRow[Podcast.Columns.silenceMode]
    quietAudioProtection = podcastRow[Podcast.Columns.quietAudioProtection]
    defaultPlaybackRate = podcastRow[Podcast.Columns.defaultPlaybackRate]

    // artwork, currentTime, and maxPlaybackTime are managed in-memory by
    // StateManager, not read from the DB row. Reading them here would cause
    // GRDB to track the columns and re-query every 3 seconds during playback.
    currentTime = .zero
    maxPlaybackTime = .zero
  }

  // MARK: - Convenience Init

  public init(from podcastEpisode: PodcastEpisode) {
    id = podcastEpisode.id
    guid = podcastEpisode.episode.unsaved.guid
    mediaURL = podcastEpisode.episode.unsaved.mediaURL
    title = podcastEpisode.title
    pubDate = podcastEpisode.pubDate
    duration = podcastEpisode.duration
    description = podcastEpisode.episode.unsaved.description
    episodeImage = podcastEpisode.episode.unsaved.image
    finishDate = podcastEpisode.finishDate
    queueOrder = podcastEpisode.queueOrder
    cacheStatus = podcastEpisode.cacheStatus
    saveInCache = podcastEpisode.saveInCache
    rating = podcastEpisode.rating
    // Tags and hasEmbedding aren't carried on PodcastEpisode; the on-deck
    // observation populates them on the next emission via the correlated
    // subqueries in `request(for:)`, so seeding empty/false here is fine.
    tagIDs = []
    hasEmbedding = false
    hasTranscript = podcastEpisode.hasTranscript
    podcastImage = podcastEpisode.podcastImage
    podcastTitle = podcastEpisode.podcastTitle
    feedURL = podcastEpisode.feedURL
    silenceMode = podcastEpisode.podcast.silenceMode
    quietAudioProtection = podcastEpisode.podcast.quietAudioProtection
    defaultPlaybackRate = podcastEpisode.podcast.defaultPlaybackRate
    currentTime = podcastEpisode.currentTime
    maxPlaybackTime = podcastEpisode.maxPlaybackTime
  }

  // MARK: - EpisodeListable

  public var episodeID: Episode.ID? { id }
  public var image: URL { episodeImage ?? podcastImage }
  public var mediaGUID: MediaGUID { MediaGUID(guid: guid, mediaURL: mediaURL) }

  // MARK: - Column Selection

  private static var episodeColumns: [any SQLSelectable] {
    [
      Episode.Columns.id,
      Episode.Columns.guid,
      Episode.Columns.mediaURL,
      Episode.Columns.title,
      Episode.Columns.pubDate,
      Episode.Columns.duration,
      Episode.Columns.description,
      Episode.Columns.image,
      Episode.Columns.finishDate,
      Episode.Columns.queueOrder,
      Episode.Columns.saveInCache,
      Episode.Columns.rating,
      Episode.Columns.cachedFilename,
      Episode.Columns.downloading,
      EpisodeTag.tagIDsSelectable,
      EpisodeEmbedding.existsSelectable,
      Episode.hasTranscriptSelectable,
    ]
  }

  private static var podcastColumns: [any SQLSelectable] {
    [
      Podcast.Columns.image,
      Podcast.Columns.title,
      Podcast.Columns.feedURL,
      Podcast.Columns.silenceMode,
      Podcast.Columns.quietAudioProtection,
      Podcast.Columns.defaultPlaybackRate,
    ]
  }

  public static func request(for episodeID: Episode.ID) -> QueryInterfaceRequest<OnDeck> {
    Episode
      .withID(episodeID)
      .select(episodeColumns)
      .including(required: Episode.podcast.select(podcastColumns))
      .asRequest(of: OnDeck.self)
  }

  // MARK: - Derived Properties

  public var chapters: [CMTime]? {
    Episode.chapters(from: description, duration: duration)
  }

  #if canImport(UIKit)
  // MARK: - Widget Equality

  public func widgetEquals(_ other: OnDeck) -> Bool {
    id == other.id
      && title == other.title
      && podcastTitle == other.podcastTitle
      && pubDate == other.pubDate
      && duration == other.duration
      && artwork === other.artwork
  }
  #endif

  // MARK: - Hashable

  // Mirrors `==`: `currentTime` is folded in so an advancing now-playing row
  // hashes differently, while `maxPlaybackTime` and `artwork` stay out.
  public func hash(into hasher: inout Hasher) {
    hasher.combine(currentTime)
    hasher.combine(id)
    hasher.combine(guid)
    hasher.combine(mediaURL)
    hasher.combine(title)
    hasher.combine(pubDate)
    hasher.combine(duration)
    hasher.combine(description)
    hasher.combine(episodeImage)
    hasher.combine(finishDate)
    hasher.combine(queueOrder)
    hasher.combine(cacheStatus)
    hasher.combine(saveInCache)
    hasher.combine(rating)
    hasher.combine(tagIDs)
    hasher.combine(hasEmbedding)
    hasher.combine(hasTranscript)
    hasher.combine(podcastImage)
    hasher.combine(podcastTitle)
    hasher.combine(feedURL)
    hasher.combine(defaultPlaybackRate)
    hasher.combine(silenceMode)
    hasher.combine(quietAudioProtection)
  }

  // MARK: - Equatable

  // `currentTime` is part of equality so SwiftUI re-renders the now-playing
  // row (progress + time-remaining) as playback advances. `maxPlaybackTime`
  // and `artwork` stay out — no list row diffs on them, and the `onDeck`
  // broadcast is `.notifyAlways` so those in-memory writes still reach the
  // play bar. The on-deck observation drops `currentTime` from its tracked
  // region (see `request(for:)`), so including it here can't wake that
  // observation on per-checkpoint writes.
  //
  // Split into two short-circuited guards — a single long `&&` chain tripped
  // the Swift type-checker's complexity budget on CI cold builds. currentTime
  // leads so the common "same row, time advanced" compare fails fast.
  public static func == (lhs: OnDeck, rhs: OnDeck) -> Bool {
    guard lhs.currentTime == rhs.currentTime,
      lhs.id == rhs.id,
      lhs.guid == rhs.guid,
      lhs.mediaURL == rhs.mediaURL,
      lhs.title == rhs.title,
      lhs.pubDate == rhs.pubDate,
      lhs.duration == rhs.duration,
      lhs.description == rhs.description,
      lhs.episodeImage == rhs.episodeImage,
      lhs.finishDate == rhs.finishDate,
      lhs.queueOrder == rhs.queueOrder
    else { return false }
    return lhs.cacheStatus == rhs.cacheStatus
      && lhs.saveInCache == rhs.saveInCache
      && lhs.rating == rhs.rating
      && lhs.tagIDs == rhs.tagIDs
      && lhs.hasEmbedding == rhs.hasEmbedding
      && lhs.hasTranscript == rhs.hasTranscript
      && lhs.podcastImage == rhs.podcastImage
      && lhs.podcastTitle == rhs.podcastTitle
      && lhs.feedURL == rhs.feedURL
      && lhs.defaultPlaybackRate == rhs.defaultPlaybackRate
      && lhs.silenceMode == rhs.silenceMode
      && lhs.quietAudioProtection == rhs.quietAudioProtection
  }
}
