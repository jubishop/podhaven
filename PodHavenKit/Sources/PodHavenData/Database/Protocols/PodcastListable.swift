// Copyright Justin Bishop, 2026

public import Foundation

public protocol PodcastListable: Identifiable, Sendable, Stringable, Hashable, Searchable
where ID: Sendable {
  // MARK: - Core Properties

  var feedURL: FeedURL { get }
  var title: String { get }
  var iTunesID: ITunesPodcastID? { get }
  var image: URL { get }
  var subscriptionDate: Date? { get }

  // MARK: - Computed Properties

  var podcastID: Podcast.ID? { get }
  var isSaved: Bool { get }
  var subscribed: Bool { get }
}

extension PodcastListable {
  public var isSaved: Bool { podcastID != nil }
  public var iTunesID: ITunesPodcastID? { nil }
  public var subscribed: Bool { subscriptionDate != nil }
}
