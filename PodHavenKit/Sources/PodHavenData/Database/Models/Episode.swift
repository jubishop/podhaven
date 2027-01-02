// Copyright Justin Bishop, 2025

public import CoreMedia
public import Foundation
public import GRDB
import IdentifiedCollections
import Logging
import PodHavenKit
import SavedMacro
public import Tagged

// MARK: - EpisodeRating

public enum EpisodeRating: String, CaseIterable, Codable, DatabaseValueConvertible, Hashable,
  Sendable
{
  case loved
  case liked
  case disliked
  case notInterested
}

public typealias GUID = Tagged<UnsavedEpisode, String>
public enum MediaURLTag {}
public typealias MediaURL = Tagged<MediaURLTag, URL>
public enum CachedURLTag {}
public typealias CachedURL = Tagged<CachedURLTag, URL>

extension CachedURL {
  public static var directory: URL {
    AppInfo.applicationSupportDirectory.appendingPathComponent("episodes")
  }

  public init(filename: String) {
    Assert.precondition(!filename.isEmpty, "A cached episode needs a filename")
    self.init(Self.directory.appendingPathComponent(filename))
  }
}

public struct MediaGUID: Codable, CustomStringConvertible, Equatable, Hashable, Sendable {
  public let guid: GUID
  public let mediaURL: MediaURL

  public init(guid: GUID, mediaURL: MediaURL) {
    self.guid = guid
    self.mediaURL = mediaURL
  }

  public var description: String {
    "GUID: \(guid.toString), MediaURL: \(mediaURL.toString)"
  }
}

private struct StoredTranscript: Codable, Hashable, Sendable {
  private enum Cache: Sendable {
    case undecoded
    case decoded(Transcript)
    case failed
  }

  private let json: String
  private let cache: ThreadSafe<Cache>

  init(_ json: String) {
    self.json = json
    cache = ThreadSafe(.undecoded)
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    self.init(try container.decode(String.self))
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(json)
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.json == rhs.json
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(json)
  }

  func decoded() throws -> Transcript? {
    try cache { cache in
      switch cache {
      case .undecoded:
        do {
          let transcript = try Transcript(decoding: json)
          cache = .decoded(transcript)
          return transcript
        } catch {
          cache = .failed
          throw error
        }
      case .decoded(let transcript):
        return transcript
      case .failed:
        return nil
      }
    }
  }
}

public struct UnsavedEpisode:
  EpisodeFoundational,
  Identifiable,
  RSSUpdatable,
  Savable,
  Searchable
{
  public var id: MediaGUID { MediaGUID(guid: guid, mediaURL: mediaURL) }
  public var episodeID: Episode.ID? { nil }

  private static let log = Log.as(LogSubsystem.Database.episode)

  public static let databaseTableName: String = "episode"

  public var podcastId: Podcast.ID?

  // Feed
  public let guid: GUID
  public let mediaURL: MediaURL
  public let title: String
  public let pubDate: Date
  public let duration: CMTime
  public let description: String?
  public let link: URL?
  public let image: URL?

  // User
  public let finishDate: Date?
  public let currentTime: CMTime
  public let maxPlaybackTime: CMTime
  // Boundary-flipped mirror of `currentTime > 0`; observation filters read it
  // so per-checkpoint playback writes stay out of their tracked regions.
  public let playbackStarted: Bool
  public let queueOrder: Int?
  public let queueDate: Date?
  private let cachedFilename: String?
  public let downloading: Bool
  public let saveInCache: Bool
  public let rating: EpisodeRating?
  public let ratingDate: Date?
  private let transcript: StoredTranscript?
  private let publisherTranscriptReferencesJSON: String?
  private let publisherTranscriptSourceJSON: String?

  public init(
    podcastId: Podcast.ID? = nil,
    guid: GUID,
    mediaURL: MediaURL,
    title: String,
    pubDate: Date?,
    duration: CMTime?,
    description: String?,
    link: URL?,
    image: URL?,
    finishDate: Date? = nil,
    currentTime: CMTime? = nil,
    maxPlaybackTime: CMTime? = nil,
    queueOrder: Int? = nil,
    queueDate: Date? = nil,
    cachedFilename: String? = nil,
    downloading: Bool = false,
    saveInCache: Bool = false,
    rating: EpisodeRating? = nil,
    ratingDate: Date? = nil,
    transcript: String? = nil,
    publisherTranscriptReferences: [PublisherTranscriptReference] = [],
    publisherTranscriptSource: PublisherTranscriptReference? = nil
  ) throws {
    self.podcastId = podcastId
    self.guid = guid
    self.mediaURL = try mediaURL.convertToHTTPSURL()
    self.title = title
    self.pubDate = pubDate ?? Date()
    self.duration = duration ?? CMTime.zero
    self.description = description
    if let link {
      do {
        self.link = try link.convertToHTTPSURL()
      } catch {
        Self.log.caughtError(
          "Invalid link URL '\(link)' for episode '\(title)'",
          error,
          level: .info
        )
        self.link = nil
      }
    } else {
      self.link = nil
    }
    if let image {
      do {
        self.image = try image.convertToHTTPSURL()
      } catch {
        Self.log.caughtError(
          "Invalid image URL '\(image)' for episode '\(title)'",
          error,
          level: .info
        )
        self.image = nil
      }
    } else {
      self.image = nil
    }
    self.finishDate = finishDate
    self.currentTime = currentTime ?? CMTime.zero
    self.maxPlaybackTime = maxPlaybackTime ?? CMTime.zero
    self.playbackStarted = self.currentTime.seconds > 0
    self.queueOrder = queueOrder
    self.queueDate = queueDate
    self.cachedFilename = cachedFilename
    self.downloading = downloading
    self.saveInCache = saveInCache
    self.rating = rating
    self.ratingDate = ratingDate
    if let transcript {
      self.transcript = StoredTranscript(transcript)
    } else {
      self.transcript = nil
    }
    self.publisherTranscriptReferencesJSON = try PublisherTranscriptReference.jsonString(
      for: publisherTranscriptReferences
    )
    self.publisherTranscriptSourceJSON = try PublisherTranscriptReference.jsonString(
      for: publisherTranscriptSource
    )
  }

  // MARK: - EpisodeFoundational

  public var mediaGUID: MediaGUID { MediaGUID(guid: guid, mediaURL: mediaURL) }
  public var cacheStatus: Episode.CacheStatus {
    .from(cachedFilename: cachedFilename, downloading: downloading)
  }

  // MARK: - Searchable

  public var searchableString: String { "\(title) - \(description ?? "")" }

  // MARK: - Chapters

  public var chapters: [CMTime]? {
    Episode.chapters(from: description, duration: duration)
  }

  // MARK: - Cached Info

  public var cachedURL: CachedURL? {
    guard let cachedFilename = cachedFilename
    else { return nil }

    return CachedURL(filename: cachedFilename)
  }

  // MARK: - Transcript

  public var hasTranscript: Bool { transcript != nil }

  public var decodedTranscript: Transcript? {
    guard let transcript else { return nil }

    do {
      return try transcript.decoded()
    } catch {
      Self.log.caughtError("Failed to decode transcript for '\(title)'", error)
      return nil
    }
  }

  public var publisherTranscriptReferences: [PublisherTranscriptReference] {
    do {
      return try PublisherTranscriptReference.decodeReferences(
        from: publisherTranscriptReferencesJSON
      )
    } catch {
      Self.log.caughtError(
        "Failed to decode publisher transcript references for '\(title)'",
        error
      )
      return []
    }
  }

  public var publisherTranscriptSource: PublisherTranscriptReference? {
    do {
      return try PublisherTranscriptReference.decodeReference(
        from: publisherTranscriptSourceJSON
      )
    } catch {
      Self.log.caughtError(
        "Failed to decode publisher transcript source for '\(title)'",
        error
      )
      return nil
    }
  }

  var publisherTranscriptReferencesJSONValue: String? {
    publisherTranscriptReferencesJSON
  }

  // MARK: - RSSUpdatable

  public var rssUpdatableColumns: [(any ColumnExpression, any SQLExpressible)] {
    [
      (Episode.Columns.guid, guid),
      (Episode.Columns.mediaURL, mediaURL),
      (Episode.Columns.title, title),
      (Episode.Columns.pubDate, pubDate),
      (Episode.Columns.description, description),
      (Episode.Columns.link, link),
      (Episode.Columns.image, image),
      (Episode.Columns.publisherTranscriptReferencesJSON, publisherTranscriptReferencesJSON),
    ]
  }

  public func rssEquals(_ other: UnsavedEpisode) -> Bool {
    guid == other.guid
      && mediaURL == other.mediaURL
      && title == other.title
      && pubDate == other.pubDate
      && description == other.description
      && link == other.link
      && image == other.image
      && publisherTranscriptReferencesJSON == other.publisherTranscriptReferencesJSON
  }

  // MARK: - Reset

  public func toOriginalUnsavedEpisode() throws -> UnsavedEpisode {
    try UnsavedEpisode(
      podcastId: podcastId,
      guid: guid,
      mediaURL: mediaURL,
      title: title,
      pubDate: pubDate,
      duration: duration,
      description: description,
      link: link,
      image: image,
      publisherTranscriptReferences: publisherTranscriptReferences
    )
  }
}

@Saved<UnsavedEpisode>
public struct Episode: EpisodeFoundational, Saved, RSSUpdatable, Searchable {
  // MARK: - EpisodeFoundational

  public var episodeID: Episode.ID? { id }

  // MARK: - Stringable / Searchable

  public var toString: String { "[\(id)] - \(unsaved.toString)" }
  public var searchableString: String { unsaved.searchableString }

  // MARK: - Associations

  public static let embedding = hasOne(EpisodeEmbedding.self)
  public static let embeddingFailure = hasOne(EpisodeEmbeddingFailure.self)
  static let episodeTags = hasMany(EpisodeTag.self)
  public static let podcast = belongsTo(Podcast.self)
  public static let tags = hasMany(Tag.self, through: episodeTags, using: EpisodeTag.tag)
    .order(\.name)
  public var podcastID: Podcast.ID {
    guard let podcastID = self.podcastId else {
      Assert.fatal("Episode \(id) is missing required podcastId")
    }

    return podcastID
  }

  // MARK: - SQL Expressions

  public static let queued: SQLExpression = Columns.queueOrder != nil
  public static let unqueued: SQLExpression = Columns.queueOrder == nil
  public static let cached: SQLExpression = Columns.cachedFilename != nil
  public static let savedInCache: SQLExpression = cached && Columns.saveInCache == true
  public static let finished: SQLExpression = Columns.finishDate != nil
  public static let unfinished: SQLExpression = Columns.finishDate == nil
  // Read the boundary-flipped flag, not currentTime: observations filtering
  // on these must not wake on per-checkpoint playback writes.
  public static let unstarted: SQLExpression = Columns.playbackStarted == false
  public static let started: SQLExpression = Columns.playbackStarted == true
  public static let previouslyQueued: SQLExpression = Columns.queueDate != nil
  public static let loved: SQLExpression = Columns.rating == EpisodeRating.loved.rawValue
  public static let liked: SQLExpression = Columns.rating == EpisodeRating.liked.rawValue
  public static let disliked: SQLExpression = Columns.rating == EpisodeRating.disliked.rawValue
  public static let notInterested: SQLExpression =
    Columns.rating == EpisodeRating.notInterested.rawValue
  public static let rated: SQLExpression = Columns.rating != nil
  // notInterested is a "rated" row (so it's excluded from `candidate`) but it
  // contributes no positive or negative signal to the recommendation engine.
  public static let hasRatingSignal: SQLExpression = loved || liked || disliked
  public static let hasCoverage: SQLExpression = Columns.playbackCoverage != nil
  public static let candidate: SQLExpression = unstarted && unfinished && !rated && unqueued
  public static let hasEmbedding: SQLExpression =
    EpisodeEmbedding
    .select(EpisodeEmbedding.Columns.episodeId)
    .contains(Columns.id)

  // The alias and derived selectable for the transcript-presence flag exposed on
  // a slim list row, so projections avoid fetching the whole transcript blob.
  // Shared so the selectable and row decoders agree on the alias.
  static let hasTranscriptColumnName: String = "hasTranscript"
  static var hasTranscriptSelectable: any SQLSelectable {
    (Columns.transcript != nil).forKey(hasTranscriptColumnName)
  }

  // Each word must match, but a word may land in either the episode's own text
  // or its parent podcast's text — so "tech daily" finds the "Daily" episode of
  // the "Tech" podcast. AND across words, OR across the two FTS mirrors per word.
  public static func matchesText(allWordsIn text: String) -> SQLExpression {
    text
      .split(separator: /\s+/)
      .compactMap { FTS5Pattern(matchingAllPrefixesIn: String($0)) }
      .map { pattern in
        EpisodeFTS.matching(pattern).select(Column.rowID).contains(Columns.id)
          || PodcastFTS.matching(pattern).select(Column.rowID).contains(Columns.podcastId)
      }
      .reduce(true.sqlExpression) { $0 && $1 }
  }

  // Playback checkpoints rewrite the progress columns on every tick. SQLite
  // reports the content trigger's `contentUpdatedAt` write as possible for
  // every episode update, so tracking it would wake on each tick too; its
  // `title` and `description` sources stay tracked.
  private static let unobservedColumnNames: Set<String> = [
    Columns.currentTime.name,
    Columns.maxPlaybackTime.name,
    Columns.lastPlayedDate.name,
    Columns.playbackCoverage.name,
    Columns.contentUpdatedAt.name,
  ]

  // Read from the schema so new columns join the tracked region of
  // observations that select them.
  public static func observedColumns(_ db: Database) throws -> [Column] {
    try db.columns(in: databaseTableName)
      .map(\.name)
      .filter { !unobservedColumnNames.contains($0) }
      .map { Column($0) }
  }

  // MARK: - Columns

  public enum Columns {
    public static let id = Column("id")
    public static let podcastId = Column("podcastId")
    public static let guid = Column("guid")
    public static let mediaURL = Column("mediaURL")
    public static let title = Column("title")
    public static let pubDate = Column("pubDate")
    public static let duration = Column("duration")
    public static let description = Column("description")
    public static let link = Column("link")
    public static let image = Column("image")
    public static let finishDate = Column("finishDate")
    public static let currentTime = Column("currentTime")
    public static let maxPlaybackTime = Column("maxPlaybackTime")
    public static let playbackStarted = Column("playbackStarted")
    public static let queueOrder = Column("queueOrder")
    public static let queueDate = Column("queueDate")
    public static let cachedFilename = Column("cachedFilename")
    public static let downloading = Column("downloading")
    public static let saveInCache = Column("saveInCache")
    public static let rating = Column("rating")
    public static let ratingDate = Column("ratingDate")
    public static let creationDate = Column("creationDate")
    public static let contentUpdatedAt = Column("contentUpdatedAt")
    public static let playbackCoverage = Column("playbackCoverage")
    public static let lastPlayedDate = Column("lastPlayedDate")
    public static let transcript = Column("transcript")
    public static let publisherTranscriptReferencesJSON = Column(
      "publisherTranscriptReferencesJSON"
    )
    public static let publisherTranscriptSourceJSON = Column("publisherTranscriptSourceJSON")
  }

  // MARK: - RSSUpdatable

  public var rssUpdatableColumns: [(any ColumnExpression, any SQLExpressible)] {
    unsaved.rssUpdatableColumns
  }

  public func rssEquals(_ other: Episode) -> Bool {
    unsaved.rssEquals(other.unsaved)
  }

  // MARK: - EpisodeFoundational

  public var mediaGUID: MediaGUID { unsaved.mediaGUID }
  public var title: String { unsaved.title }
  public var pubDate: Date { unsaved.pubDate }
  public var description: String? { unsaved.description }
  public var duration: CMTime { unsaved.duration }
  public var currentTime: CMTime { unsaved.currentTime }
  public var maxPlaybackTime: CMTime { unsaved.maxPlaybackTime }
  public var queueDate: Date? { unsaved.queueDate }
  public var queueOrder: Int? { unsaved.queueOrder }
  public var cacheStatus: CacheStatus { unsaved.cacheStatus }
  public var saveInCache: Bool { unsaved.saveInCache }
  public var finishDate: Date? { unsaved.finishDate }
  public var rating: EpisodeRating? { unsaved.rating }
  public var ratingDate: Date? { unsaved.ratingDate }

  // MARK: - Derived Passthroughs
  public var cachedURL: CachedURL? { unsaved.cachedURL }
  public var hasTranscript: Bool { unsaved.hasTranscript }
  public var decodedTranscript: Transcript? { unsaved.decodedTranscript }
  public var publisherTranscriptReferences: [PublisherTranscriptReference] {
    unsaved.publisherTranscriptReferences
  }
  public var publisherTranscriptSource: PublisherTranscriptReference? {
    unsaved.publisherTranscriptSource
  }

  // MARK: - Reset

  public func toOriginalUnsavedEpisode() throws -> UnsavedEpisode {
    try unsaved.toOriginalUnsavedEpisode()
  }

  // MARK: - Cache Status

  public enum CacheStatus: Hashable, Sendable {
    case uncached
    case caching
    case cached

    public static func from(
      cachedFilename: String?,
      downloading: Bool
    ) -> CacheStatus {
      if cachedFilename != nil { return .cached }
      if downloading { return .caching }
      return .uncached
    }
  }
}

// MARK: - Publisher Transcript References

extension Episode {
  private static let log = Log.as(LogSubsystem.Database.episode)

  // Reads only the references column, so writers comparing references skip
  // the transcript and other payload columns. Nil when the episode is gone.
  public static func publisherTranscriptReferences(
    for episodeID: Episode.ID,
    in db: Database
  ) throws -> [PublisherTranscriptReference]? {
    guard
      let row =
        try Episode
        .withID(episodeID)
        .select(Columns.publisherTranscriptReferencesJSON)
        .asRequest(of: Row.self)
        .fetchOne(db)
    else { return nil }

    do {
      return try PublisherTranscriptReference.decodeReferences(
        from: row[Columns.publisherTranscriptReferencesJSON]
      )
    } catch {
      log.caughtError(
        "Failed to decode publisher transcript references for episode \(episodeID)",
        error
      )
      return []
    }
  }
}

// MARK: - Chapter Parsing

extension Episode {
  // Parses timestamps (e.g. "2:15", "14:30", "1:02:15") from the description
  // and returns them as sorted CMTimes. Returns nil if none are found.
  public static func chapters(from description: String?, duration: CMTime) -> [CMTime]? {
    guard let description else { return nil }

    var seen = Set<Int>()
    let times: [CMTime] = unsafe description.matches(of: Timestamp.regex)
      .compactMap { match in
        guard let totalSeconds = Timestamp.parse(match.output) else { return nil }

        // Skip zero timestamps (episode start) and duplicates.
        guard totalSeconds > 0, seen.insert(totalSeconds).inserted else { return nil }

        // Skip timestamps that exceed the episode duration.
        let time = CMTime.seconds(Double(totalSeconds))
        if time > duration { return nil }

        return time
      }
      .sorted()

    guard !times.isEmpty else { return nil }
    return times
  }
}

// MARK: - DerivableRequest

extension DerivableRequest<Episode> {
  public func queued() -> Self {
    filter(Episode.queued)
  }

  public func unqueued() -> Self {
    filter(Episode.unqueued)
  }
}
