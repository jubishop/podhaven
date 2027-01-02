// Copyright Justin Bishop, 2025

import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

enum ShareHelpers {
  static func shareURL(with url: URL) throws -> URL {
    try #require(ShareExtensionContract.url(scheme: "podhaven", sharing: url))
  }

  static func itunesPodcastURL(for itunesID: String, withTitle title: String) -> URL {
    URL.valid("https://podcasts.apple.com/us/podcast/\(title)/id\(itunesID)")
  }

  static func itunesEpisodeURL(for podcastID: String, episodeID: String, withTitle title: String)
    -> URL
  {
    URL.valid("https://podcasts.apple.com/us/podcast/\(title)/id\(podcastID)?i=\(episodeID)")
  }

  static func podcastURL(feedURL: String) throws -> URL {
    try #require(ShareURL.podcast(feedURL: FeedURL(URL.valid(feedURL))))
  }

  static func episodeURL(feedURL: String, guid: String) throws -> URL {
    try #require(ShareURL.episode(feedURL: FeedURL(URL.valid(feedURL)), guid: GUID(guid)))
  }

  static func episodeURL(feedURL: String, guid: String, startTime: Int) throws -> URL {
    try #require(
      ShareURL.episode(
        feedURL: FeedURL(URL.valid(feedURL)),
        guid: GUID(guid),
        startTime: startTime
      )
    )
  }
}
