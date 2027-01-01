// Copyright Justin Bishop, 2025

import Foundation

@testable import PodHaven

enum ShareHelpers {
  static func shareURL(with url: URL) -> URL {
    ShareExtensionContract.url(scheme: "podhaven", sharing: url)!
  }

  static func itunesPodcastURL(for itunesID: String, withTitle title: String) -> URL {
    URL.valid("https://podcasts.apple.com/us/podcast/\(title)/id\(itunesID)")
  }

  static func itunesEpisodeURL(for podcastID: String, episodeID: String, withTitle title: String)
    -> URL
  {
    URL.valid("https://podcasts.apple.com/us/podcast/\(title)/id\(podcastID)?i=\(episodeID)")
  }

  static func podcastURL(feedURL: String) -> URL {
    ShareURL.podcast(feedURL: FeedURL(URL.valid(feedURL)))!
  }

  static func episodeURL(feedURL: String, guid: String) -> URL {
    ShareURL.episode(feedURL: FeedURL(URL.valid(feedURL)), guid: GUID(guid))!
  }

  static func episodeURL(feedURL: String, guid: String, startTime: Int) -> URL {
    ShareURL.episode(
      feedURL: FeedURL(URL.valid(feedURL)),
      guid: GUID(guid),
      startTime: startTime
    )!
  }
}
