// Copyright Justin Bishop, 2026

public import CoreMedia
public import Foundation
public import Tagged

public struct WidgetEpisode: Equatable, Identifiable, Sendable {
  public let id: Episode.ID
  public let title: String
  public let pubDate: Date
  public let duration: CMTime
  public let episodeImage: URL?
  public let podcastImage: URL

  public var image: URL { episodeImage ?? podcastImage }

  public init(_ podcastEpisode: PodcastEpisode) {
    id = podcastEpisode.id
    title = podcastEpisode.title
    pubDate = podcastEpisode.pubDate
    duration = podcastEpisode.duration
    episodeImage = podcastEpisode.episode.image
    podcastImage = podcastEpisode.podcast.image
  }

  public init(_ episode: ListablePodcastEpisode) {
    id = episode.id
    title = episode.title
    pubDate = episode.pubDate
    duration = episode.duration
    episodeImage = episode.episodeImage
    podcastImage = episode.podcastImage
  }
}
