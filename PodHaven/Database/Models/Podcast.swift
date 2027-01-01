// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import Logging
import PodHavenKit
import SavedMacro
import Tagged

typealias FeedURL = Tagged<UnsavedPodcast, URL>
typealias PodcastFilter =
  @Sendable (QueryInterfaceRequest<Podcast>) -> QueryInterfaceRequest<Podcast>

struct UnsavedPodcast:
  Identifiable,
  PodcastDisplayable,
  RSSUpdatable,
  Savable,
  Stringable
{
  var id: FeedURL { feedURL }
  var podcastID: Podcast.ID? { nil }

  static let databaseTableName: String = "podcast"

  // Feed
  let feedURL: FeedURL
  let iTunesID: ITunesPodcastID?
  let title: String
  let image: URL
  let description: String
  let link: URL?

  // User
  let lastUpdate: Date
  let subscriptionDate: Date?
  let silenceMode: SilenceMode?
  let quietAudioProtection: QuietAudioProtection?
  let defaultPlaybackRate: Double?
  let queueAllEpisodes: QueueAllEpisodes
  let autoQueueLimit: Int?
  let cacheAllEpisodes: CacheAllEpisodes
  let alwaysTranscribeNewEpisodes: Bool
  let notifyNewEpisodes: Bool
  let freshnessCadence: FreshnessCadence?

  // Refresh
  private let feedETag: String?
  private let feedLastModified: String?
  private let feedValidatorsBuild: String?
  let refreshFailureCount: Int

  // Validators stored by another build are ignored, so feed parsing changes
  // reach feeds that haven't changed since.
  static let currentFeedValidatorsBuild = "\(AppInfo.version) (\(AppInfo.gitCommitHash))"

  private static let log = Log.as(LogSubsystem.Database.podcast)

  init(
    feedURL: FeedURL,
    iTunesID: ITunesPodcastID? = nil,
    title: String,
    image: URL,
    description: String,
    link: URL?,
    lastUpdate: Date? = nil,
    subscriptionDate: Date? = nil,
    defaultPlaybackRate: Double? = nil,
    silenceMode: SilenceMode? = nil,
    quietAudioProtection: QuietAudioProtection? = nil,
    queueAllEpisodes: QueueAllEpisodes = .never,
    autoQueueLimit: Int? = nil,
    cacheAllEpisodes: CacheAllEpisodes = .never,
    alwaysTranscribeNewEpisodes: Bool = false,
    notifyNewEpisodes: Bool = false,
    freshnessCadence: FreshnessCadence? = nil
  ) throws {
    self.feedURL = try feedURL.convertToHTTPSURL()
    self.iTunesID = iTunesID
    self.title = title
    self.image = try image.convertToHTTPSURL()
    self.description = description
    if let link {
      do {
        self.link = try link.convertToHTTPSURL()
      } catch {
        Self.log.caughtError(
          "Invalid link URL '\(link)' for podcast '\(title)'",
          error,
          level: .info
        )
        self.link = nil
      }
    } else {
      self.link = nil
    }
    self.lastUpdate = lastUpdate ?? Date.epoch
    self.subscriptionDate = subscriptionDate
    self.silenceMode = silenceMode
    self.quietAudioProtection = quietAudioProtection
    self.defaultPlaybackRate = defaultPlaybackRate
    self.queueAllEpisodes = queueAllEpisodes
    self.autoQueueLimit = autoQueueLimit
    self.cacheAllEpisodes = cacheAllEpisodes
    self.alwaysTranscribeNewEpisodes = alwaysTranscribeNewEpisodes
    self.notifyNewEpisodes = notifyNewEpisodes
    self.freshnessCadence = freshnessCadence
    self.feedETag = nil
    self.feedLastModified = nil
    self.feedValidatorsBuild = nil
    self.refreshFailureCount = 0
  }

  // MARK: - Savable

  var toString: String { "(\(feedURL.toString)) - \(title)" }
  var searchableString: String { "\(title) - \(description)" }

  // MARK: - Settings

  var settings: PodcastSettings {
    PodcastSettings(
      silenceMode: silenceMode,
      quietAudioProtection: quietAudioProtection,
      defaultPlaybackRate: defaultPlaybackRate,
      queueAllEpisodes: queueAllEpisodes,
      autoQueueLimit: autoQueueLimit,
      cacheAllEpisodes: cacheAllEpisodes,
      alwaysTranscribeNewEpisodes: alwaysTranscribeNewEpisodes,
      notifyNewEpisodes: notifyNewEpisodes,
      freshnessCadence: freshnessCadence
    )
  }

  // MARK: - Refresh

  var feedValidators: HTTPValidators? {
    guard feedValidatorsBuild == Self.currentFeedValidatorsBuild else { return nil }
    return HTTPValidators(eTag: feedETag, lastModified: feedLastModified)
  }

  // MARK: - RSSUpdatable

  var rssUpdatableColumns: [(any ColumnExpression, any SQLExpressible)] {
    [
      (Podcast.Columns.feedURL, feedURL),
      (Podcast.Columns.title, title),
      (Podcast.Columns.image, image),
      (Podcast.Columns.description, description),
      (Podcast.Columns.link, link),
    ]
  }

  func rssEquals(_ other: UnsavedPodcast) -> Bool {
    feedURL == other.feedURL
      && title == other.title
      && image == other.image
      && description == other.description
      && link == other.link
  }

  // MARK: - Helpers

  func getOrCreatePodcast() async throws -> Podcast {
    try await Podcast.getOrCreate(feedURL, iTunesID: iTunesID)
  }

  // MARK: - Reset

  func toOriginalUnsavedPodcast() throws -> UnsavedPodcast {
    try UnsavedPodcast(
      feedURL: feedURL,
      iTunesID: iTunesID,
      title: title,
      image: image,
      description: description,
      link: link
    )
  }
}

@Saved<UnsavedPodcast>
struct Podcast: PodcastDisplayable, Saved, RSSUpdatable {
  // MARK: - Associations

  static let episodes = hasMany(Episode.self).order(\.pubDate.desc)
  static let podcastTags = hasMany(PodcastTag.self)
  static let tags = hasMany(Tag.self, through: podcastTags, using: PodcastTag.tag).order(\.name)

  // MARK: - SQL Expressions

  static let subscribed: SQLExpression = Columns.subscriptionDate != nil
  static let unsubscribed: SQLExpression = Columns.subscriptionDate == nil

  // Mirrors `RecommendationRepo.resolveFreshnessCadences`: a podcast resolves to
  // a cadence via `freshnessCadence ?? inferredFreshnessCadence`. Shows with
  // neither set are indeterminate and match no cadence.
  static func resolvedFreshnessCadence(_ cadence: FreshnessCadence) -> SQLExpression {
    let raw = cadence.rawValue
    return Columns.freshnessCadence == raw
      || (Columns.freshnessCadence == nil && Columns.inferredFreshnessCadence == raw)
  }

  static func queuesAllEpisodes(_ value: QueueAllEpisodes) -> SQLExpression {
    Columns.queueAllEpisodes == value.rawValue
  }

  static func cachesAllEpisodes(_ value: CacheAllEpisodes) -> SQLExpression {
    Columns.cacheAllEpisodes == value.rawValue
  }

  static let notifiesNewEpisodes: SQLExpression = Columns.notifyNewEpisodes == true

  // MARK: - PodcastFilters

  static func hasTag(_ tagID: Tag.ID) -> PodcastFilter {
    { $0.joining(required: Podcast.podcastTags.filter(PodcastTag.Columns.tagId == tagID)) }
  }

  // MARK: - Columns

  enum Columns {
    static let id = Column("id")
    static let creationDate = Column("creationDate")
    static let feedURL = Column("feedURL")
    static let iTunesID = Column("iTunesID")
    static let title = Column("title")
    static let image = Column("image")
    static let description = Column("description")
    static let link = Column("link")
    static let lastUpdate = Column("lastUpdate")
    static let subscriptionDate = Column("subscriptionDate")
    static let silenceMode = Column("silenceMode")
    static let quietAudioProtection = Column("quietAudioProtection")
    static let defaultPlaybackRate = Column("defaultPlaybackRate")
    static let queueAllEpisodes = Column("queueAllEpisodes")
    static let autoQueueLimit = Column("autoQueueLimit")
    static let cacheAllEpisodes = Column("cacheAllEpisodes")
    static let alwaysTranscribeNewEpisodes = Column("alwaysTranscribeNewEpisodes")
    static let notifyNewEpisodes = Column("notifyNewEpisodes")
    static let freshnessCadence = Column("freshnessCadence")
    static let inferredFreshnessCadence = Column("inferredFreshnessCadence")
    static let contentUpdatedAt = Column("contentUpdatedAt")
    static let feedETag = Column("feedETag")
    static let feedLastModified = Column("feedLastModified")
    static let feedValidatorsBuild = Column("feedValidatorsBuild")
    static let refreshFailureCount = Column("refreshFailureCount")
    static let refreshBackoffUntil = Column("refreshBackoffUntil")
  }

  // MARK: - RSSUpdatable

  var rssUpdatableColumns: [(any ColumnExpression, any SQLExpressible)] {
    unsaved.rssUpdatableColumns
  }

  func rssEquals(_ other: Podcast) -> Bool {
    unsaved.rssEquals(other.unsaved)
  }

  // MARK: - PodcastListable

  var podcastID: Podcast.ID? { id }

  // MARK: - PodcastDisplayable

  var feedURL: FeedURL { unsaved.feedURL }
  var iTunesID: ITunesPodcastID? { unsaved.iTunesID }
  var image: URL { unsaved.image }
  var title: String { unsaved.title }
  var description: String { unsaved.description }
  var link: URL? { unsaved.link }
  var subscriptionDate: Date? { unsaved.subscriptionDate }

  // MARK: - Helpers

  static func getOrCreate(
    _ feedURL: FeedURL,
    iTunesID: ITunesPodcastID? = nil
  ) async throws -> Podcast {
    let repo = Container.shared.repo()

    if let existingPodcast = try await repo.podcast(feedURL, iTunesID: iTunesID) {
      return existingPodcast
    }

    // Podcast doesn't exist by our keys, parse feed to discover resolved URL
    let podcastFeed = try await PodcastFeed.parse(feedURL)

    // The parsed feed may have a different feedURL (redirect/itunes:new-feed-url).
    // Check if that resolved URL matches an existing podcast.
    if podcastFeed.updatedFeedURL != feedURL {
      if let existingPodcast = try await repo.podcast(
        podcastFeed.updatedFeedURL,
        iTunesID: iTunesID
      ) {
        if existingPodcast.iTunesID == nil, let iTunesID {
          try await repo.updateITunesID(existingPodcast.id, iTunesID: iTunesID)
        }
        return existingPodcast
      }
    }

    let podcastSeries = try await repo.insertSeries(
      try podcastFeed.toUnsavedSeries(iTunesID: iTunesID)
    )
    return podcastSeries.podcast
  }

  // MARK: - Reset

  func toOriginalUnsavedPodcast() throws -> UnsavedPodcast {
    try unsaved.toOriginalUnsavedPodcast()
  }
}

// MARK: - DerivableRequest

extension DerivableRequest<Podcast> {
  func subscribed() -> Self {
    filter(Podcast.subscribed)
  }

  func unsubscribed() -> Self {
    filter(Podcast.unsubscribed)
  }
}
