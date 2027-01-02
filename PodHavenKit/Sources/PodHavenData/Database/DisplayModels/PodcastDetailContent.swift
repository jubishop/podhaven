// Copyright Justin Bishop, 2026

public import Foundation
public import Tagged

public struct PodcastDetailContent: PodcastDisplayable, Hashable, Sendable {
  public let podcastID: Podcast.ID?
  public let feedURL: FeedURL
  public let iTunesID: ITunesPodcastID?
  public let image: URL
  public let title: String
  public let subscriptionDate: Date?
  public let toString: String
  public let searchableString: String
  public let description: String
  public let link: URL?
  public let loaded: DisplayedPodcast?

  public var id: FeedURL { feedURL }

  public init(initial listed: ListedPodcast) {
    podcastID = listed.podcastID
    feedURL = listed.feedURL
    iTunesID = listed.iTunesID
    image = listed.image
    title = listed.title
    subscriptionDate = listed.subscriptionDate
    toString = listed.toString
    searchableString = listed.searchableString
    description = listed.description
    link = listed.link
    loaded = nil
  }

  public init(loaded displayed: DisplayedPodcast) {
    podcastID = displayed.podcastID
    feedURL = displayed.feedURL
    iTunesID = displayed.iTunesID
    image = displayed.image
    title = displayed.title
    subscriptionDate = displayed.subscriptionDate
    toString = displayed.toString
    searchableString = displayed.searchableString
    description = displayed.description
    link = displayed.link
    loaded = displayed
  }
}
