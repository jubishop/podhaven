// Copyright Justin Bishop, 2025

public import CoreMedia
public import Foundation

public struct UnsavedPodcastEpisode:
  Codable,
  EpisodeDisplayable,
  Equatable,
  Hashable,
  Stringable
{
  public var id: MediaGUID { unsavedEpisode.id }

  // MARK: - Stringable / Searchable

  public var toString: String { unsavedEpisode.toString }
  public var searchableString: String {
    "\(unsavedPodcast.searchableString) - \(unsavedEpisode.searchableString)"
  }

  // MARK: - Data

  public let unsavedPodcast: UnsavedPodcast
  public let unsavedEpisode: UnsavedEpisode

  public init(unsavedPodcast: UnsavedPodcast, unsavedEpisode: UnsavedEpisode) {
    self.unsavedPodcast = unsavedPodcast
    self.unsavedEpisode = unsavedEpisode
  }

  // MARK: - EpisodeDisplayable

  public var feedURL: FeedURL { unsavedPodcast.feedURL }
  public var podcastTitle: String { unsavedPodcast.title }
  public var image: URL { unsavedEpisode.image ?? unsavedPodcast.image }
  public var podcastImage: URL { unsavedPodcast.image }
  public var saveInCache: Bool { unsavedEpisode.saveInCache }

  // MARK: - EpisodeFoundational

  public var episodeID: Episode.ID? { nil }
  public var mediaGUID: MediaGUID { unsavedEpisode.id }
  public var title: String { unsavedEpisode.title }
  public var pubDate: Date { unsavedEpisode.pubDate }
  public var description: String? { unsavedEpisode.description }
  public var duration: CMTime { unsavedEpisode.duration }
  public var currentTime: CMTime { unsavedEpisode.currentTime }
  public var queueDate: Date? { unsavedEpisode.queueDate }
  public var queueOrder: Int? { unsavedEpisode.queueOrder }
  public var cacheStatus: Episode.CacheStatus { unsavedEpisode.cacheStatus }
  public var finishDate: Date? { unsavedEpisode.finishDate }
  public var rating: EpisodeRating? { unsavedEpisode.rating }
  public var hasTranscript: Bool { unsavedEpisode.hasTranscript }
}
