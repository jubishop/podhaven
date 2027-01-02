// Copyright Justin Bishop, 2025

public import CoreMedia
public import Foundation
public import GRDB
import IdentifiedCollections
public import Tagged

public struct PodcastEpisode:
  Codable,
  EpisodeDisplayable,
  Equatable,
  FetchableRecord,
  Hashable
{
  public var id: Episode.ID { episode.id }

  // MARK: - Data

  public let podcast: Podcast
  public let episode: Episode

  public init(podcast: Podcast, episode: Episode) {
    self.podcast = podcast
    self.episode = episode
  }

  // MARK: - EpisodeDisplayable

  public var feedURL: FeedURL { podcast.feedURL }
  public var podcastTitle: String { podcast.title }
  public var image: URL { episode.image ?? podcast.image }
  public var podcastImage: URL { podcast.image }
  public var saveInCache: Bool { episode.saveInCache }

  // MARK: - EpisodeFoundational

  public var episodeID: Episode.ID? { id }
  public var mediaGUID: MediaGUID { episode.unsaved.id }
  public var title: String { episode.title }
  public var pubDate: Date { episode.pubDate }
  public var description: String? { episode.description }
  public var duration: CMTime { episode.duration }
  public var currentTime: CMTime { episode.currentTime }
  public var maxPlaybackTime: CMTime { episode.maxPlaybackTime }
  public var queueDate: Date? { episode.queueDate }
  public var queueOrder: Int? { episode.queueOrder }
  public var cacheStatus: Episode.CacheStatus { episode.cacheStatus }
  public var finishDate: Date? { episode.finishDate }
  public var rating: EpisodeRating? { episode.rating }
  public var hasTranscript: Bool { episode.hasTranscript }
  public var chapters: [CMTime]? { episode.unsaved.chapters }

  // MARK: - Reset

  public func toOriginalUnsavedPodcastEpisode() throws -> UnsavedPodcastEpisode {
    UnsavedPodcastEpisode(
      unsavedPodcast: try podcast.toOriginalUnsavedPodcast(),
      unsavedEpisode: try episode.toOriginalUnsavedEpisode()
    )
  }
}

public struct ResolvedPodcastEpisode<Source: Sendable>: Sendable {
  public let source: Source
  public let podcastEpisode: PodcastEpisode

  public init(source: Source, podcastEpisode: PodcastEpisode) {
    self.source = source
    self.podcastEpisode = podcastEpisode
  }
}
