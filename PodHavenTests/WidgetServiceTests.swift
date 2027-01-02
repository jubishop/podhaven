// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import SwiftUI
import Tagged
import Testing

@testable import PodHaven

@Suite("of WidgetService deep links", .container)
@MainActor class WidgetServiceTests {
  @DynamicInjected(\.navigation) private var navigation
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sheet) private var sheet
  @DynamicInjected(\.stateManager) private var stateManager
  @DynamicInjected(\.widgetService) private var widgetService

  @Test(
    "each widget link keeps its URL and the app parses it back",
    arguments: [
      (WidgetDeepLink.nowPlaying, "podhaven://widget/now-playing"),
      (WidgetDeepLink.nowPlayingEpisode, "podhaven://widget/now-playing/episode"),
      (WidgetDeepLink.queue, "podhaven://widget/queue"),
      (WidgetDeepLink.queueEpisode(12345), "podhaven://widget/queue/12345"),
    ]
  )
  func linkRoundTrips(link: WidgetDeepLink, url: String) {
    #expect(link.url.absoluteString == url)
    #expect(WidgetService.isWidgetURL(link.url))
    #expect(WidgetDeepLink(url: link.url) == link)
  }

  @Test(
    "a URL outside the widget links does not parse",
    arguments: ["podhaven://widget/unknown", "podhaven://notification/queue/1"]
  )
  func unknownURLDoesNotParse(url: String) throws {
    let url = try #require(URL(string: url))
    #expect(WidgetDeepLink(url: url) == nil)
  }

  @Test("the now-playing link presents the play bar sheet on Up Next")
  func nowPlayingLinkPresentsPlayBarSheet() async {
    navigation.currentTab = .podcasts

    await widgetService.handleIncomingURL(WidgetDeepLink.nowPlaying.url)
    // The sheet holds its view model, which holds the container.
    defer { sheet.dismiss() }

    #expect(navigation.currentTab == .upNext)
    #expect(sheet.config != nil)
    #expect(sheet.config?.userID == nil)
  }

  @Test("the now-playing episode link presents the on-deck episode's detail")
  func nowPlayingEpisodeLinkPresentsOnDeckDetail() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    stateManager.setOnDeck(podcastEpisode)
    navigation.currentTab = .podcasts

    await widgetService.handleIncomingURL(WidgetDeepLink.nowPlayingEpisode.url)

    #expect(navigation.currentTab == .upNext)
    try await Wait.until(
      { @MainActor in self.sheet.config?.userID == AnyHashable(podcastEpisode.id) },
      { "The on-deck episode's detail sheet should be presented" }
    )
  }

  @Test("the queue link dismisses any sheet and shows Up Next")
  func queueLinkShowsUpNext() async {
    navigation.currentTab = .podcasts
    sheet { Text("test") }

    await widgetService.handleIncomingURL(WidgetDeepLink.queue.url)

    #expect(navigation.currentTab == .upNext)
    #expect(sheet.config == nil)
  }

  @Test("a queue episode link shows that episode")
  func queueEpisodeLinkShowsEpisode() async throws {
    let created = try await Create.podcastEpisode()
    let podcastEpisode = try #require(await repo.podcastEpisode(created.episode.id))

    await widgetService.handleIncomingURL(
      WidgetDeepLink.queueEpisode(podcastEpisode.episode.id.rawValue).url
    )

    #expect(navigation.currentTab == .podcasts)
    #expect(navigation.podcasts.path.last == .episode(DisplayedEpisode(podcastEpisode)))
  }

  @Test("a queue episode link for a missing episode shows Up Next")
  func missingQueueEpisodeLinkShowsUpNext() async {
    navigation.currentTab = .podcasts

    await widgetService.handleIncomingURL(WidgetDeepLink.queueEpisode(99999).url)

    #expect(navigation.currentTab == .upNext)
    #expect(navigation.podcasts.path.isEmpty)
  }
}
