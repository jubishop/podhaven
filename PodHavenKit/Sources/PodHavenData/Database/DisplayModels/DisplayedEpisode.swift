// Copyright Justin Bishop, 2026

public import CoreMedia
public import Foundation

public struct DisplayedEpisode:
  EpisodeDisplayable,
  Hashable,
  Sendable
{
  public enum Source: Hashable, Sendable {
    case saved(PodcastEpisode)
    case unsaved(UnsavedPodcastEpisode)

    public var canonicalEpisode: any EpisodeDisplayable {
      switch self {
      case .saved(let episode): return episode
      case .unsaved(let episode): return episode
      }
    }
  }

  public let source: Source

  public init(_ episode: PodcastEpisode) { source = .saved(episode) }
  public init(_ episode: UnsavedPodcastEpisode) { source = .unsaved(episode) }

  // MARK: - Identifiable

  public var id: MediaGUID { mediaGUID }

  // MARK: - Hashable / Equatable

  public func hash(into hasher: inout Hasher) { hasher.combine(source) }
  public static func == (lhs: DisplayedEpisode, rhs: DisplayedEpisode) -> Bool {
    lhs.source == rhs.source
  }

  // MARK: - EpisodeListable

  public var feedURL: FeedURL { source.canonicalEpisode.feedURL }
  public var image: URL { source.canonicalEpisode.image }
  public var podcastImage: URL { source.canonicalEpisode.podcastImage }
  public var saveInCache: Bool { source.canonicalEpisode.saveInCache }

  // MARK: - EpisodeFoundational

  public var episodeID: Episode.ID? { source.canonicalEpisode.episodeID }
  public var mediaGUID: MediaGUID { source.canonicalEpisode.mediaGUID }
  public var title: String { source.canonicalEpisode.title }
  public var pubDate: Date { source.canonicalEpisode.pubDate }
  public var duration: CMTime { source.canonicalEpisode.duration }
  public var currentTime: CMTime { source.canonicalEpisode.currentTime }
  public var queueOrder: Int? { source.canonicalEpisode.queueOrder }
  public var cacheStatus: Episode.CacheStatus { source.canonicalEpisode.cacheStatus }
  public var finishDate: Date? { source.canonicalEpisode.finishDate }
  public var rating: EpisodeRating? { source.canonicalEpisode.rating }
  public var hasTranscript: Bool {
    switch source {
    case .saved(let episode): return episode.hasTranscript
    case .unsaved(let episode): return episode.hasTranscript
    }
  }

  // MARK: - EpisodeDisplayable

  public var podcastTitle: String { source.canonicalEpisode.podcastTitle }
  public var description: String? { source.canonicalEpisode.description }
  public var queueDate: Date? { source.canonicalEpisode.queueDate }
}
