// Copyright Justin Bishop, 2026

import AVFoundation
import Foundation
import GRDB
import IdentifiedCollections
import PodHavenKit
import Tagged

// Episode Detail's shape of a saved episode: its podcast and the episode
// columns the detail reads, without the transcript JSON, which
// `Observatory.transcript(_:)` observes on its own. It isn't an `Episode`, so
// nothing can save it back over the stored transcript.
struct PodcastEpisodeDetail:
  EpisodeDisplayable,
  FetchableRecord,
  Hashable,
  Identifiable,
  Sendable
{
  // MARK: - Data

  let podcast: Podcast
  let id: Episode.ID
  let guid: GUID
  let mediaURL: MediaURL
  let title: String
  let pubDate: Date
  let duration: CMTime
  let description: String?
  let currentTime: CMTime
  let queueOrder: Int?
  let queueDate: Date?
  let cacheStatus: Episode.CacheStatus
  let saveInCache: Bool
  let finishDate: Date?
  let rating: EpisodeRating?
  let hasTranscript: Bool
  private let link: URL?
  private let episodeImage: URL?
  private let publisherTranscriptReferencesJSON: String?

  // MARK: - EpisodeDisplayable

  var episodeID: Episode.ID? { id }
  var mediaGUID: MediaGUID { MediaGUID(guid: guid, mediaURL: mediaURL) }
  var feedURL: FeedURL { podcast.feedURL }
  var image: URL { episodeImage ?? podcast.image }
  var podcastImage: URL { podcast.image }
  var podcastTitle: String { podcast.title }

  // MARK: - Request

  static func request(_ episodeID: Episode.ID) -> QueryInterfaceRequest<Episode> {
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

  init(row: Row) throws {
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

  init(_ podcastEpisode: PodcastEpisode) {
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

  func toOriginalUnsavedPodcastEpisode() throws -> UnsavedPodcastEpisode {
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
struct PodcastEpisodeDetailWithTags: Equatable, FetchableRecord, Sendable {
  let detail: PodcastEpisodeDetail
  let tags: IdentifiedArrayOf<Tag>

  init(row: Row) throws {
    detail = try PodcastEpisodeDetail(row: row)
    tags = IdentifiedArrayOf(
      uniqueElements: try (row.prefetchedRows["tags"] ?? []).map { try Tag(row: $0) }
    )
  }
}
