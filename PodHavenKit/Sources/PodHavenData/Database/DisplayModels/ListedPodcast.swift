// Copyright Justin Bishop, 2026

public import Foundation
public import Tagged

public struct ListedPodcast:
  PodcastDisplayable,
  Searchable,
  Hashable,
  Sendable
{
  public enum Source: Hashable, Sendable {
    case saved(ListablePodcast)
    case unsavedSearchResult(UnsavedPodcast)
    case savedSearchResult(SavedSearchResultPodcast)

    // Canonical podcast used to forward most list fields. For savedSearchResult
    // this is the saved podcast — not the bridged search row.
    var canonicalPodcast: any PodcastListable {
      switch self {
      case .saved(let podcast): return podcast
      case .unsavedSearchResult(let podcast): return podcast
      case .savedSearchResult(let result): return result.savedPodcast
      }
    }

    public var id: FeedURL { canonicalPodcast.feedURL }

    // Diverges from `id` only for `.savedSearchResult` — the original
    // search-row URL stays the slot key even after the row bridges to a
    // saved podcast with a different feedURL.
    public var slotID: FeedURL {
      if case .savedSearchResult(let result) = self { return result.resultFeedURL }
      return canonicalPodcast.feedURL
    }

    public var podcastID: Podcast.ID? { canonicalPodcast.podcastID }
    public var feedURL: FeedURL { canonicalPodcast.feedURL }
    public var iTunesID: ITunesPodcastID? { canonicalPodcast.iTunesID }
    public var image: URL { canonicalPodcast.image }
    public var title: String { canonicalPodcast.title }
    public var subscriptionDate: Date? { canonicalPodcast.subscriptionDate }
    public var toString: String { canonicalPodcast.toString }

    // Header fields beyond `PodcastListable`. The .saved arm has no list-row
    // source for these — surface the same placeholder the detail view already
    // showed pre-hydration; .savedSearchResult forwards the original search
    // metadata, .unsavedSearchResult its own.
    public var description: String {
      switch self {
      case .saved: return ""
      case .unsavedSearchResult(let podcast): return podcast.description
      case .savedSearchResult(let result): return result.originalPodcast.description
      }
    }

    public var link: URL? {
      switch self {
      case .saved: return nil
      case .unsavedSearchResult(let podcast): return podcast.link
      case .savedSearchResult(let result): return result.originalPodcast.link
      }
    }

    // For savedSearchResult, search uses the original (unsaved) search description,
    // not the saved podcast's searchableString.
    public var searchableString: String {
      if case .savedSearchResult(let result) = self {
        return result.originalPodcast.searchableString
      }
      return canonicalPodcast.searchableString
    }

    public var savedSearchResult: SavedSearchResultPodcast? {
      guard case .savedSearchResult(let result) = self else { return nil }
      return result
    }

    public var unsavedSearchResult: UnsavedPodcast? {
      guard case .unsavedSearchResult(let podcast) = self else { return nil }
      return podcast
    }

    public func searchMetadata(
      episodeCount: Int,
      mostRecentEpisodeDate: Date?
    ) -> SearchMetadata? {
      switch self {
      case .saved: return nil
      case .unsavedSearchResult(let podcast):
        return SearchMetadata(
          podcast: podcast,
          episodeCount: episodeCount,
          mostRecentEpisodeDate: mostRecentEpisodeDate
        )
      case .savedSearchResult(let result):
        return SearchMetadata(
          podcast: result.originalPodcast,
          episodeCount: result.originalEpisodeCount,
          mostRecentEpisodeDate: result.originalMostRecentEpisodeDate
        )
      }
    }
  }

  public struct SearchMetadata: Hashable, Sendable {
    public let podcast: UnsavedPodcast
    public let episodeCount: Int
    public let mostRecentEpisodeDate: Date?
  }

  public let source: Source

  public init(saved podcast: ListablePodcast) { source = .saved(podcast) }
  public init(unsavedSearchResult podcast: UnsavedPodcast) {
    source = .unsavedSearchResult(podcast)
  }
  public init(savedSearchResult: SavedSearchResultPodcast) {
    source = .savedSearchResult(savedSearchResult)
  }

  // MARK: - PodcastListable

  public var id: FeedURL { source.id }
  public var slotID: FeedURL { source.slotID }
  public var podcastID: Podcast.ID? { source.podcastID }
  public var feedURL: FeedURL { source.feedURL }
  public var iTunesID: ITunesPodcastID? { source.iTunesID }
  public var image: URL { source.image }
  public var title: String { source.title }
  public var subscriptionDate: Date? { source.subscriptionDate }
  public var toString: String { source.toString }
  public var searchableString: String { source.searchableString }

  // MARK: - PodcastDisplayable

  public var description: String { source.description }
  public var link: URL? { source.link }

  // MARK: - Hashable / Equatable

  public func hash(into hasher: inout Hasher) { hasher.combine(source) }
  public static func == (lhs: ListedPodcast, rhs: ListedPodcast) -> Bool {
    lhs.source == rhs.source
  }

  // MARK: - Helpers

  public var savedSearchResult: SavedSearchResultPodcast? { source.savedSearchResult }
  public var unsavedSearchResult: UnsavedPodcast? { source.unsavedSearchResult }

  public func searchMetadata(
    episodeCount: Int,
    mostRecentEpisodeDate: Date?
  ) -> SearchMetadata? {
    // The arguments only apply to unsaved search results; saved search results
    // already carry the original metadata needed to restore the search row.
    source.searchMetadata(
      episodeCount: episodeCount,
      mostRecentEpisodeDate: mostRecentEpisodeDate
    )
  }
}
