// Copyright Justin Bishop, 2026

import Foundation
import PodHavenData
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

@Suite("of ShareURL tests")
struct ShareURLTests {
  @Test("that episode URL includes startTime query parameter")
  func episodeURLWithStartTime() throws {
    let feedURL = FeedURL(URL.valid("https://example.com/feed.rss"))
    let guid = GUID("episode-123")

    let url = try #require(ShareURL.episode(feedURL: feedURL, guid: guid, startTime: 90))

    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    let startTimeItem = components.queryItems?.first { $0.name == "startTime" }
    #expect(startTimeItem?.value == "90")
  }

  @Test("that episode URL without startTime omits query parameter")
  func episodeURLWithoutStartTime() throws {
    let feedURL = FeedURL(URL.valid("https://example.com/feed.rss"))
    let guid = GUID("episode-123")

    let url = try #require(ShareURL.episode(feedURL: feedURL, guid: guid))

    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    let startTimeItem = components.queryItems?.first { $0.name == "startTime" }
    #expect(startTimeItem == nil)
  }
}
