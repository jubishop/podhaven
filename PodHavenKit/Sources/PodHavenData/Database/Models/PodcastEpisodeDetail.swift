// Copyright Justin Bishop, 2026

public import CoreMedia
public import Foundation
public import GRDB
public import IdentifiedCollections
import PodHavenKit
public import Tagged

// Episode Detail's shape of a saved episode: its podcast and the episode
// columns the detail reads, without the transcript JSON, which
// `Observatory.transcript(_:)` observes on its own. It isn't an `Episode`, so
// nothing can save it back over the stored transcript.
public struct PodcastEpisodeDetail:
  EpisodeDisplayable,
  FetchableRecord,
  Hashable,
  Identifiable,
  Sendable
{
  // MARK: - Data

  public let podcast: Podcast
  public let id: Episode.ID
  public let guid: GUID
  public let mediaURL: MediaURL
  public let title: String
  public let pubDate: Date
  public let duration: CMTime
  public let description: String?
  public let currentTime: CMTime
  public let queueOrder: Int?
  public let queueDate: Date?
  public let cacheStatus: Episode.CacheStatus
  public let saveInCache: Bool
  public let finishDate: Date?
  public let rating: EpisodeRating?
  public let hasTranscript: Bool
  private let link: URL?
  private let episodeImage: URL?
  private let publisherTranscriptReferencesJSON: String?

  // MARK: - EpisodeDisplayable

  public var episodeID: Episode.ID? { id }
  public var mediaGUID: MediaGUID { MediaGUID(guid: guid, mediaURL: mediaURL) }
  public var feedURL: FeedURL { podcast.feedURL }
  public var image: URL { episodeImage ?? podcast.image }
  public var podcastImage: URL { podcast.image }
  public var podcastTitle: String { podcast.title }

  // MARK: - Request

  public static func request(_ episodeID: Episode.ID) -> QueryInterfaceRequest<Episode> {
    Episode
      .withID(episodeID)
      .select(
        Episode.Columns.id,
        Episode.Columns.guid,
        Episode.Columns.mediaURL,
        Episode.Columns.title,
        Episode.Columns.pubDate,
        Episode.Columns.duration,
        Episode.Columns.description,
        Episode.Columns.link,
        Episode.Columns.image,
        Episode.Columns.finishDate,
        Episode.Columns.currentTime,
        Episode.Columns.queueOrder,
        Episode.Columns.queueDate,
        Episode.Columns.cachedFilename,
        Episode.Columns.downloading,
        Episode.Columns.saveInCache,
        Episode.Columns.rating,
        Episode.Columns.publisherTranscriptReferencesJSON,
        Episode.hasTranscriptSelectable
      )
      .including(required: Episode.podcast)
  }

  // MARK: - FetchableRecord

  public init(row: Row) throws {
    guard let podcastRow = row.scopes["podcast"] else {
      Assert.fatal("PodcastEpisodeDetail requires podcast scope via including(required:)")
    }
    podcast = try Podcast(row: podcastRow)
    id = row[Episode.Columns.id]
    guid = row[Episode.Columns.guid]
    mediaURL = row[Episode.Columns.mediaURL]
    title = row[Episode.Columns.title]
    pubDate = row[Episode.Columns.pubDate]
    duration = row[Episode.Columns.duration]
    description = row[Episode.Columns.description]
    link = row[Episode.Columns.link]
    episodeImage = row[Episode.Columns.image]
    finishDate = row[Episode.Columns.finishDate]
    currentTime = row[Episode.Columns.currentTime]
    queueOrder = row[Episode.Columns.queueOrder]
    queueDate = row[Episode.Columns.queueDate]
    cacheStatus = .from(
      cachedFilename: row[Episode.Columns.cachedFilename] as String?,
      downloading: row[Episode.Columns.downloading] as Bool
    )
    saveInCache = row[Episode.Columns.saveInCache]
    rating = row[Episode.Columns.rating]
    publisherTranscriptReferencesJSON = row[Episode.Columns.publisherTranscriptReferencesJSON]
    hasTranscript = row[Episode.hasTranscriptColumnName]
  }

  // MARK: - In-Memory Projection

  public init(_ podcastEpisode: PodcastEpisode) {
    let episode = podcastEpisode.episode
    podcast = podcastEpisode.podcast
    id = episode.id
    guid = episode.guid
    mediaURL = episode.mediaURL
    title = episode.title
    pubDate = episode.pubDate
    duration = episode.duration
    description = episode.description
    link = episode.link
    episodeImage = episode.image
    finishDate = episode.finishDate
    currentTime = episode.currentTime
    queueOrder = episode.queueOrder
    queueDate = episode.queueDate
    cacheStatus = episode.cacheStatus
    saveInCache = episode.saveInCache
    rating = episode.rating
    publisherTranscriptReferencesJSON = episode.unsaved.publisherTranscriptReferencesJSONValue
    hasTranscript = episode.hasTranscript
  }

  // MARK: - Reset

  public func toOriginalUnsavedPodcastEpisode() throws -> UnsavedPodcastEpisode {
    UnsavedPodcastEpisode(
      unsavedPodcast: try podcast.toOriginalUnsavedPodcast(),
      unsavedEpisode: try UnsavedEpisode(
        podcastId: podcast.id,
        guid: guid,
        mediaURL: mediaURL,
        title: title,
        pubDate: pubDate,
        duration: duration,
        description: description,
        link: link,
        image: episodeImage,
        publisherTranscriptReferences: try PublisherTranscriptReference.decodeReferences(
          from: publisherTranscriptReferencesJSON
        )
      )
    )
  }
}

// What `Observatory.podcastEpisodeDetail(_:)` emits.
public struct PodcastEpisodeDetailWithTags: Equatable, FetchableRecord, Sendable {
  public let detail: PodcastEpisodeDetail
  public let tags: IdentifiedArrayOf<Tag>

  public init(row: Row) throws {
    detail = try PodcastEpisodeDetail(row: row)
    tags = IdentifiedArrayOf(
      uniqueElements: try (row.prefetchedRows["tags"] ?? []).map { try Tag(row: $0) }
    )
  }
}
