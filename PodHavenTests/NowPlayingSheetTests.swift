// Copyright Justin Bishop, 2027

import FactoryKit
import Logging
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import SwiftUI
import Testing

@testable import PodHaven

@Suite("of now playing sheet tests", .container)
@MainActor class NowPlayingSheetTests {
  @DynamicInjected(\.alert) private var alert
  @DynamicInjected(\.navigation) private var navigation
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.sheet) private var sheet

  @Test("showOnDeckEpisodeDetail with nothing on deck sets tab to upNext and keeps the sheet")
  func showOnDeckEpisodeDetailWithoutOnDeck() {
    navigation.currentTab = .settings
    sheet { Text("test") }
    let presented = sheet.config

    navigation.showOnDeckEpisodeDetail()

    #expect(navigation.currentTab == .upNext)
    #expect(sheet.config === presented)
  }

  @Test("showOnDeckEpisodeDetail sets tab to upNext and presents the on-deck episode's detail")
  func showOnDeckEpisodeDetail() async throws {
    let podcastEpisode = try await putOnDeck()
    navigation.currentTab = .settings

    navigation.showOnDeckEpisodeDetail()

    #expect(navigation.currentTab == .upNext)
    try await waitForSheet(id: podcastEpisode.id)
  }

  @Test("presentOnDeckEpisodeDetail presents the on-deck episode's detail on the current tab")
  func presentOnDeckEpisodeDetail() async throws {
    let podcastEpisode = try await putOnDeck()
    navigation.currentTab = .podcasts

    navigation.presentOnDeckEpisodeDetail()

    try await waitForSheet(id: podcastEpisode.id)
    #expect(navigation.currentTab == .podcasts)
  }

  @Test("presentOnDeckEpisodeDetail alerts instead of presenting when the fetch fails")
  func presentOnDeckEpisodeDetailFetchFailureAlerts() async throws {
    _ = try await putOnDeck()
    let fakeRepo = try #require(repo as? FakeRepo)
    fakeRepo.podcastEpisodeFetchError(TestError.simulatedFailure)

    try await LogCapture.withSink { sink in
      navigation.presentOnDeckEpisodeDetail()

      let alert = alert
      try await Wait.until(
        { @MainActor in alert.config != nil },
        { "A failed on-deck fetch should alert" }
      )
      #expect(sheet.config == nil)
      #expect(
        sink.captured()
          .contains {
            $0.level == .error && $0.message.contains("presentOnDeckEpisodeDetail: failed to fetch")
          }
      )
    }
  }

  @Test("presentOnDeckEpisodeDetail logs a cancelled fetch without alerting")
  func presentOnDeckEpisodeDetailCancelledFetchDoesNotAlert() async throws {
    _ = try await putOnDeck()
    let fakeRepo = try #require(repo as? FakeRepo)
    fakeRepo.podcastEpisodeFetchError(CancellationError())

    try await LogCapture.withSink { sink in
      navigation.presentOnDeckEpisodeDetail()

      try await Wait.until(
        {
          sink.captured()
            .contains {
              $0.message.contains("presentOnDeckEpisodeDetail: failed to fetch")
            }
        },
        { "A cancelled on-deck fetch should be logged" }
      )
      #expect(alert.config == nil)
      #expect(sheet.config == nil)
    }
  }

  @Test("showPlayBarSheet sets tab to upNext and presents the play bar sheet")
  func showPlayBarSheet() {
    navigation.currentTab = .settings

    navigation.showPlayBarSheet()
    // The sheet holds its view model, which holds the container.
    defer { sheet.dismiss() }

    #expect(navigation.currentTab == .upNext)
    #expect(sheet.config != nil)
    #expect(sheet.config?.userID == nil)
  }

  @Test("presentPlayBarSheet presents the play bar sheet on the current tab")
  func presentPlayBarSheet() {
    navigation.currentTab = .podcasts

    navigation.presentPlayBarSheet(viewModel: PlayBarViewModel())
    // The sheet holds its view model, which holds the container.
    defer { sheet.dismiss() }

    #expect(navigation.currentTab == .podcasts)
    #expect(sheet.config != nil)
    #expect(sheet.config?.userID == nil)
  }

  // MARK: - Helpers

  private func putOnDeck() async throws -> PodcastEpisode {
    let podcastEpisode = try await Create.podcastEpisode()
    sharedState.$onDeck.new(OnDeck(from: podcastEpisode))
    return podcastEpisode
  }

  private func waitForSheet(id: Episode.ID) async throws {
    let sheet = sheet
    try await Wait.until(
      { @MainActor in sheet.config?.userID == AnyHashable(id) },
      { "The on-deck episode's detail sheet should be presented" }
    )
  }
}
