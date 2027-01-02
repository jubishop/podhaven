// Copyright Justin Bishop, 2026

public import CoreMedia
public import Foundation

public struct EpisodeDetailContent:
  EpisodeDisplayable,
  Hashable,
  Sendable
{
  public let episodeID: Episode.ID?
  public let mediaGUID: MediaGUID
  public let feedURL: FeedURL
  public let title: String
  public let pubDate: Date
  public let duration: CMTime
  public let currentTime: CMTime
  public let queueOrder: Int?
  public let cacheStatus: Episode.CacheStatus
  public let saveInCache: Bool
  public let finishDate: Date?
  public let rating: EpisodeRating?
  public let hasTranscript: Bool
  public let image: URL
  public let podcastImage: URL
  public let podcastTitle: String
  public let description: String?
  public let queueDate: Date?
  public let isLoaded: Bool

  public var id: MediaGUID { mediaGUID }

  public init(initial listed: ListedEpisode) {
    episodeID = listed.episodeID
    mediaGUID = listed.mediaGUID
    feedURL = listed.feedURL
    title = listed.title
    pubDate = listed.pubDate
    duration = listed.duration
    currentTime = listed.currentTime
    queueOrder = listed.queueOrder
    cacheStatus = listed.cacheStatus
    saveInCache = listed.saveInCache
    finishDate = listed.finishDate
    rating = listed.rating
    hasTranscript = listed.hasTranscript
    image = listed.image
    podcastImage = listed.podcastImage
    podcastTitle = listed.podcastTitle
    description = listed.description
    queueDate = listed.queueDate
    isLoaded = false
  }

  public init(loaded displayed: some EpisodeDisplayable) {
    episodeID = displayed.episodeID
    mediaGUID = displayed.mediaGUID
    feedURL = displayed.feedURL
    title = displayed.title
    pubDate = displayed.pubDate
    duration = displayed.duration
    currentTime = displayed.currentTime
    queueOrder = displayed.queueOrder
    cacheStatus = displayed.cacheStatus
    saveInCache = displayed.saveInCache
    finishDate = displayed.finishDate
    rating = displayed.rating
    hasTranscript = displayed.hasTranscript
    image = displayed.image
    podcastImage = displayed.podcastImage
    podcastTitle = displayed.podcastTitle
    description = displayed.description
    queueDate = displayed.queueDate
    isLoaded = true
  }
}
