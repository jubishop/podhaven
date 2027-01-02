// Copyright Justin Bishop, 2026

public import CoreMedia
public import Foundation
import GRDB
public import Tagged

public struct ListedEpisode:
  EpisodeDisplayable,
  Hashable,
  Sendable
{
  public enum Source: Hashable, Sendable {
    case saved(ListablePodcastEpisode)
    case unsaved(UnsavedPodcastEpisode)

    public var canonicalEpisode: any EpisodeListable {
      switch self {
      case .saved(let episode): return episode
      case .unsaved(let episode): return episode
      }
    }

    public var episodeID: Episode.ID? { canonicalEpisode.episodeID }
    public var feedURL: FeedURL { canonicalEpisode.feedURL }
    public var mediaGUID: MediaGUID { canonicalEpisode.mediaGUID }
    public var title: String { canonicalEpisode.title }
    public var pubDate: Date { canonicalEpisode.pubDate }
    public var duration: CMTime { canonicalEpisode.duration }
    public var currentTime: CMTime { canonicalEpisode.currentTime }
    public var queueOrder: Int? { canonicalEpisode.queueOrder }
    public var cacheStatus: Episode.CacheStatus { canonicalEpisode.cacheStatus }
    public var finishDate: Date? { canonicalEpisode.finishDate }
    public var image: URL { canonicalEpisode.image }
    public var podcastImage: URL { canonicalEpisode.podcastImage }
    public var saveInCache: Bool { canonicalEpisode.saveInCache }
    public var hasTranscript: Bool { canonicalEpisode.hasTranscript }
    public var rating: EpisodeRating? { canonicalEpisode.rating }
    public var hasEmbedding: Bool { canonicalEpisode.hasEmbedding }

    // Header fields beyond `EpisodeListable`. The .saved arm has no list-row
    // source for `description` — surface the same nil placeholder the detail
    // view already showed pre-hydration; both arms carry `podcastTitle`.
    public var podcastTitle: String {
      switch self {
      case .saved(let episode): return episode.podcastTitle
      case .unsaved(let episode): return episode.podcastTitle
      }
    }

    public var description: String? {
      switch self {
      case .saved: return nil
      case .unsaved(let episode): return episode.description
      }
    }

    public var queueDate: Date? {
      switch self {
      case .saved(let episode): return episode.queueDate
      case .unsaved(let episode): return episode.queueDate
      }
    }
    public var creationDate: Date? {
      switch self {
      case .saved(let episode): return episode.creationDate
      case .unsaved: return nil
      }
    }

    public var tagIDs: Set<Tag.ID>? {
      switch self {
      case .saved(let episode): return episode.tagIDs
      case .unsaved: return nil
      }
    }

    public var searchableString: String {
      switch self {
      case .saved(let episode): return episode.searchableString
      case .unsaved(let episode): return episode.searchableString
      }
    }

    public var unsaved: UnsavedPodcastEpisode? {
      guard case .unsaved(let episode) = self else { return nil }
      return episode
    }
  }

  public let source: Source

  public init(_ episode: ListablePodcastEpisode) { source = .saved(episode) }
  public init(_ episode: UnsavedPodcastEpisode) { source = .unsaved(episode) }

  // MARK: - Identifiable

  public var id: MediaGUID { mediaGUID }

  // MARK: - Hashable / Equatable

  public func hash(into hasher: inout Hasher) { hasher.combine(source) }
  public static func == (lhs: ListedEpisode, rhs: ListedEpisode) -> Bool {
    lhs.source == rhs.source
  }

  // MARK: - EpisodeListable

  public var episodeID: Episode.ID? { source.episodeID }
  public var feedURL: FeedURL { source.feedURL }
  public var mediaGUID: MediaGUID { source.mediaGUID }
  public var title: String { source.title }
  public var pubDate: Date { source.pubDate }
  public var duration: CMTime { source.duration }
  public var currentTime: CMTime { source.currentTime }
  public var queueOrder: Int? { source.queueOrder }
  public var cacheStatus: Episode.CacheStatus { source.cacheStatus }
  public var finishDate: Date? { source.finishDate }
  public var image: URL { source.image }
  public var podcastImage: URL { source.podcastImage }
  public var saveInCache: Bool { source.saveInCache }
  public var hasTranscript: Bool { source.hasTranscript }
  public var rating: EpisodeRating? { source.rating }
  public var tagIDs: Set<Tag.ID>? { source.tagIDs }
  public var creationDate: Date? { source.creationDate }
  public var hasEmbedding: Bool { source.hasEmbedding }

  // MARK: - EpisodeDisplayable

  public var podcastTitle: String { source.podcastTitle }
  public var description: String? { source.description }
  public var queueDate: Date? { source.queueDate }

  // MARK: - Searchable

  public var searchableString: String { source.searchableString }

  public var unsaved: UnsavedPodcastEpisode? { source.unsaved }
}
