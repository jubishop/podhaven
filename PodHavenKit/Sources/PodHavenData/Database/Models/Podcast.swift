// Copyright Justin Bishop, 2025

public import Foundation
public import GRDB
import IdentifiedCollections
import Logging
import PodHavenKit
import SavedMacro
public import Tagged

public typealias FeedURL = Tagged<UnsavedPodcast, URL>
public typealias PodcastFilter =
  @Sendable (QueryInterfaceRequest<Podcast>) -> QueryInterfaceRequest<Podcast>

public struct UnsavedPodcast:
  Identifiable,
  PodcastDisplayable,
  RSSUpdatable,
  Savable,
  Stringable
{
  public var id: FeedURL { feedURL }
  public var podcastID: Podcast.ID? { nil }

  public static let databaseTableName: String = "podcast"

  // Feed
  public let feedURL: FeedURL
  public let iTunesID: ITunesPodcastID?
  public let title: String
  public let image: URL
  public let description: String
  public let link: URL?

  // User
  public let lastUpdate: Date
  public let subscriptionDate: Date?
  public let silenceMode: SilenceMode?
  public let quietAudioProtection: QuietAudioProtection?
  public let defaultPlaybackRate: Double?
  public let queueAllEpisodes: QueueAllEpisodes
  public let autoQueueLimit: Int?
  public let cacheAllEpisodes: CacheAllEpisodes
  public let alwaysTranscribeNewEpisodes: Bool
  public let notifyNewEpisodes: Bool
  public let freshnessCadence: FreshnessCadence?

  // Refresh
  private let feedETag: String?
  private let feedLastModified: String?
  private let feedValidatorsBuild: String?
  public let refreshFailureCount: Int

  // Validators stored by another build are ignored, so feed parsing changes
  // reach feeds that haven't changed since.
  public static let currentFeedValidatorsBuild = "\(AppInfo.version) (\(AppInfo.gitCommitHash))"

  private static let log = Log.as(LogSubsystem.Database.podcast)

  public init(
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

  public var toString: String { "(\(feedURL.toString)) - \(title)" }
  public var searchableString: String { "\(title) - \(description)" }

  // MARK: - Settings

  public var settings: PodcastSettings {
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

  public var feedValidators: HTTPValidators? {
    guard feedValidatorsBuild == Self.currentFeedValidatorsBuild else { return nil }
    return HTTPValidators(eTag: feedETag, lastModified: feedLastModified)
  }

  // MARK: - RSSUpdatable

  public var rssUpdatableColumns: [(any ColumnExpression, any SQLExpressible)] {
    [
      (Podcast.Columns.feedURL, feedURL),
      (Podcast.Columns.title, title),
      (Podcast.Columns.image, image),
      (Podcast.Columns.description, description),
      (Podcast.Columns.link, link),
    ]
  }

  public func rssEquals(_ other: UnsavedPodcast) -> Bool {
    feedURL == other.feedURL
      && title == other.title
      && image == other.image
      && description == other.description
      && link == other.link
  }

  // MARK: - Reset

  public func toOriginalUnsavedPodcast() throws -> UnsavedPodcast {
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
public struct Podcast: PodcastDisplayable, Saved, RSSUpdatable {
  // MARK: - Associations

  public static let episodes = hasMany(Episode.self).order(\.pubDate.desc)
  public static let podcastTags = hasMany(PodcastTag.self)
  public static let tags = hasMany(Tag.self, through: podcastTags, using: PodcastTag.tag)
    .order(\.name)

  // MARK: - SQL Expressions

  public static let subscribed: SQLExpression = Columns.subscriptionDate != nil
  public static let unsubscribed: SQLExpression = Columns.subscriptionDate == nil

  // Mirrors `RecommendationRepo.resolveFreshnessCadences`: a podcast resolves to
  // a cadence via `freshnessCadence ?? inferredFreshnessCadence`. Shows with
  // neither set are indeterminate and match no cadence.
  public static func resolvedFreshnessCadence(_ cadence: FreshnessCadence) -> SQLExpression {
    let raw = cadence.rawValue
    return Columns.freshnessCadence == raw
      || (Columns.freshnessCadence == nil && Columns.inferredFreshnessCadence == raw)
  }

  public static func queuesAllEpisodes(_ value: QueueAllEpisodes) -> SQLExpression {
    Columns.queueAllEpisodes == value.rawValue
  }

  public static func cachesAllEpisodes(_ value: CacheAllEpisodes) -> SQLExpression {
    Columns.cacheAllEpisodes == value.rawValue
  }

  public static let notifiesNewEpisodes: SQLExpression = Columns.notifyNewEpisodes == true

  // MARK: - PodcastFilters

  public static func hasTag(_ tagID: Tag.ID) -> PodcastFilter {
    { $0.joining(required: Podcast.podcastTags.filter(PodcastTag.Columns.tagId == tagID)) }
  }

  // MARK: - Columns

  public enum Columns {
    public static let id = Column("id")
    public static let creationDate = Column("creationDate")
    public static let feedURL = Column("feedURL")
    public static let iTunesID = Column("iTunesID")
    public static let title = Column("title")
    public static let image = Column("image")
    public static let description = Column("description")
    public static let link = Column("link")
    public static let lastUpdate = Column("lastUpdate")
    public static let subscriptionDate = Column("subscriptionDate")
    public static let silenceMode = Column("silenceMode")
    public static let quietAudioProtection = Column("quietAudioProtection")
    public static let defaultPlaybackRate = Column("defaultPlaybackRate")
    public static let queueAllEpisodes = Column("queueAllEpisodes")
    public static let autoQueueLimit = Column("autoQueueLimit")
    public static let cacheAllEpisodes = Column("cacheAllEpisodes")
    public static let alwaysTranscribeNewEpisodes = Column("alwaysTranscribeNewEpisodes")
    public static let notifyNewEpisodes = Column("notifyNewEpisodes")
    public static let freshnessCadence = Column("freshnessCadence")
    public static let inferredFreshnessCadence = Column("inferredFreshnessCadence")
    public static let contentUpdatedAt = Column("contentUpdatedAt")
    public static let feedETag = Column("feedETag")
    public static let feedLastModified = Column("feedLastModified")
    public static let feedValidatorsBuild = Column("feedValidatorsBuild")
    public static let refreshFailureCount = Column("refreshFailureCount")
    public static let refreshBackoffUntil = Column("refreshBackoffUntil")
  }

  // MARK: - RSSUpdatable

  public var rssUpdatableColumns: [(any ColumnExpression, any SQLExpressible)] {
    unsaved.rssUpdatableColumns
  }

  public func rssEquals(_ other: Podcast) -> Bool {
    unsaved.rssEquals(other.unsaved)
  }

  // MARK: - PodcastListable

  public var podcastID: Podcast.ID? { id }

  // MARK: - PodcastDisplayable

  public var feedURL: FeedURL { unsaved.feedURL }
  public var iTunesID: ITunesPodcastID? { unsaved.iTunesID }
  public var image: URL { unsaved.image }
  public var title: String { unsaved.title }
  public var description: String { unsaved.description }
  public var link: URL? { unsaved.link }
  public var subscriptionDate: Date? { unsaved.subscriptionDate }

  // MARK: - Reset

  public func toOriginalUnsavedPodcast() throws -> UnsavedPodcast {
    try unsaved.toOriginalUnsavedPodcast()
  }
}

// MARK: - DerivableRequest

extension DerivableRequest<Podcast> {
  public func subscribed() -> Self {
    filter(Podcast.subscribed)
  }

  public func unsubscribed() -> Self {
    filter(Podcast.unsubscribed)
  }
}
