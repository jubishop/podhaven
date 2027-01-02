// Copyright Justin Bishop, 2026

public import Foundation
public import Tagged

public struct DisplayedPodcast:
  PodcastDisplayable,
  Searchable,
  Stringable,
  Hashable,
  Sendable
{
  public enum Source: Hashable, Sendable {
    case saved(Podcast)
    case unsaved(UnsavedPodcast)

    var canonicalPodcast: any PodcastDisplayable {
      switch self {
      case .saved(let podcast): return podcast
      case .unsaved(let podcast): return podcast
      }
    }

    public var settings: PodcastSettings {
      switch self {
      case .saved(let podcast): return podcast.unsaved.settings
      case .unsaved(let podcast): return podcast.settings
      }
    }
  }

  public let source: Source

  public init(_ podcast: Podcast) { source = .saved(podcast) }
  public init(_ podcast: UnsavedPodcast) { source = .unsaved(podcast) }

  // MARK: - Identifiable

  public var id: FeedURL { feedURL }

  // MARK: - Hashable / Equatable

  public func hash(into hasher: inout Hasher) { hasher.combine(source) }
  public static func == (lhs: DisplayedPodcast, rhs: DisplayedPodcast) -> Bool {
    lhs.source == rhs.source
  }

  // MARK: - Stringable / Searchable

  public var toString: String { source.canonicalPodcast.toString }
  public var searchableString: String { source.canonicalPodcast.searchableString }

  // MARK: - PodcastListable

  public var podcastID: Podcast.ID? { source.canonicalPodcast.podcastID }
  public var feedURL: FeedURL { source.canonicalPodcast.feedURL }
  public var iTunesID: ITunesPodcastID? { source.canonicalPodcast.iTunesID }
  public var image: URL { source.canonicalPodcast.image }
  public var title: String { source.canonicalPodcast.title }
  public var subscriptionDate: Date? { source.canonicalPodcast.subscriptionDate }
  public var subscribed: Bool { source.canonicalPodcast.subscribed }

  // MARK: - PodcastDisplayable

  public var description: String { source.canonicalPodcast.description }
  public var link: URL? { source.canonicalPodcast.link }

  // MARK: - Settings

  public var settings: PodcastSettings { source.settings }
}
