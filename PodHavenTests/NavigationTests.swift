// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import Logging
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import SwiftUI
import Testing

@testable import PodHaven

@Suite("of Navigation tests", .container)
@MainActor class NavigationTests {
  @DynamicInjected(\.alert) private var alert
  @DynamicInjected(\.navigation) private var navigation
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.sheet) private var sheet

  private func presentSheet() {
    sheet { Text("test") }
  }

  // MARK: - Settings Navigation

  @Test("showOPMLImport dismisses sheet, sets tab, and sets settings path")
  func showOPMLImport() {
    presentSheet()
    #expect(sheet.config != nil)

    navigation.showOPMLImport()

    #expect(sheet.config == nil)
    #expect(navigation.currentTab == .settings)
    #expect(navigation.settings.path == [.settingsSection(.opml)])
  }

  @Test("showOPMLImport keeps a single OPML entry when invoked repeatedly")
  func showOPMLImportIsIdempotent() {
    navigation.showOPMLImport()
    navigation.showOPMLImport()
    navigation.showOPMLImport()

    #expect(navigation.settings.path == [.settingsSection(.opml)])
  }

  @Test("showTagsSettings dismisses sheet, sets tab, and sets settings path")
  func showTagsSettings() {
    presentSheet()
    #expect(sheet.config != nil)

    navigation.showTagsSettings()

    #expect(sheet.config == nil)
    #expect(navigation.currentTab == .settings)
    #expect(navigation.settings.path == [.settingsSection(.tags)])
  }

  @Test("showFeedback dismisses sheet, sets tab, and sets settings path")
  func showFeedback() {
    presentSheet()
    #expect(sheet.config != nil)

    navigation.showFeedback()

    #expect(sheet.config == nil)
    #expect(navigation.currentTab == .settings)
    #expect(navigation.settings.path == [.settingsSection(.feedback)])
  }

  // MARK: - Search Navigation

  @Test("showSharedUnsavedPodcastSeries dismisses sheet, sets tab, and sets search path")
  func showSharedUnsavedPodcastSeries() throws {
    let series = UnsavedPodcastSeries(unsavedPodcast: try Create.unsavedPodcast())

    presentSheet()

    navigation.showSharedUnsavedPodcastSeries(series)

    #expect(sheet.config == nil)
    #expect(navigation.currentTab == .search)
    #expect(navigation.search.path == [.unsavedPodcastSeries(series)])
  }

  @Test(
    "showSharedEpisode dismisses sheet, sets tab, and sets search path with series and episode"
  )
  func showSharedEpisode() throws {
    let unsavedPodcast = try Create.unsavedPodcast()
    let unsavedEpisode = try Create.unsavedEpisode()
    let series = UnsavedPodcastSeries(
      unsavedPodcast: unsavedPodcast,
      unsavedEpisodes: [unsavedEpisode]
    )

    presentSheet()

    navigation.showSharedEpisode(
      unsavedPodcastSeries: series,
      unsavedEpisode: unsavedEpisode
    )

    #expect(sheet.config == nil)
    #expect(navigation.currentTab == .search)
    #expect(
      navigation.search.path == [
        .unsavedPodcastSeries(series),
        .episode(
          DisplayedEpisode(
            UnsavedPodcastEpisode(
              unsavedPodcast: unsavedPodcast,
              unsavedEpisode: unsavedEpisode
            )
          )
        ),
      ]
    )
  }

  // MARK: - UpNext Navigation

  @Test("showOnDeckEpisodeDetail with nothing on deck sets tab to upNext and keeps the sheet")
  func showOnDeckEpisodeDetailWithoutOnDeck() {
    navigation.currentTab = .settings
    presentSheet()
    let presented = sheet.config

    navigation.showOnDeckEpisodeDetail()

    #expect(navigation.currentTab == .upNext)
    #expect(sheet.config === presented)
  }

  @Test("showUpNext dismisses sheet and sets tab to upNext")
  func showUpNext() {
    navigation.currentTab = .settings
    presentSheet()

    navigation.showUpNext()

    #expect(sheet.config == nil)
    #expect(navigation.currentTab == .upNext)
  }

  // MARK: - Now Playing Sheets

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

  // MARK: - Podcast Navigation

  @Test("showPodcastList dismisses sheet, sets tab, and sets podcasts path")
  func showPodcastList() {
    presentSheet()

    navigation.showPodcastList(.subscribed)

    #expect(sheet.config == nil)
    #expect(navigation.currentTab == .podcasts)
    #expect(navigation.podcasts.path == [.podcastsViewType(.subscribed)])
  }

  @Test("showPodcast dismisses sheet, sets tab, and sets podcasts path")
  func showPodcast() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let podcast = podcastEpisode.podcast

    presentSheet()

    navigation.showPodcast(podcast)

    #expect(sheet.config == nil)
    #expect(navigation.currentTab == .podcasts)
    #expect(
      navigation.podcasts.path == [
        .podcastsViewType(.unsubscribed), .podcast(DisplayedPodcast(podcast)),
      ]
    )
  }

  @Test("showEpisode dismisses sheet, sets tab, and sets podcasts path")
  func showEpisode() async throws {
    let podcastEpisode = try await Create.podcastEpisode(
      UnsavedPodcastEpisode(
        unsavedPodcast: Create.unsavedPodcast(subscriptionDate: Date()),
        unsavedEpisode: Create.unsavedEpisode()
      )
    )

    presentSheet()

    navigation.showEpisode(podcastEpisode)

    #expect(sheet.config == nil)
    #expect(navigation.currentTab == .podcasts)
    #expect(
      navigation.podcasts.path == [
        .podcastsViewType(.subscribed), .podcast(DisplayedPodcast(podcastEpisode.podcast)),
        .episode(DisplayedEpisode(podcastEpisode)),
      ]
    )
  }

  @Test("showEpisode with startTime includes startTime in destination")
  func showEpisodeWithStartTime() async throws {
    let podcastEpisode = try await Create.podcastEpisode(
      UnsavedPodcastEpisode(
        unsavedPodcast: Create.unsavedPodcast(subscriptionDate: Date()),
        unsavedEpisode: Create.unsavedEpisode()
      )
    )

    navigation.showEpisode(podcastEpisode, startTime: 90)

    guard case .episode(_, let startTime) = navigation.podcasts.path[safe: 2] else {
      Issue.record("Expected navigation to episode")
      return
    }
    #expect(startTime == 90)
  }

  @Test("showEpisode with startTime produces different destination than without")
  func showEpisodeStartTimeChangesDestionation() async throws {
    let podcastEpisode = try await Create.podcastEpisode(
      UnsavedPodcastEpisode(
        unsavedPodcast: Create.unsavedPodcast(subscriptionDate: Date()),
        unsavedEpisode: Create.unsavedEpisode()
      )
    )

    let withoutStartTime = Navigation.Destination.episode(DisplayedEpisode(podcastEpisode))
    let withStartTime = Navigation.Destination.episode(
      DisplayedEpisode(podcastEpisode),
      startTime: 90
    )
    #expect(withoutStartTime != withStartTime)
  }

  // MARK: - Same-Tab Sheet Dismissal

  @Test("showOPMLImport dismisses sheet even when already on settings tab")
  func showOPMLImportSameTab() {
    navigation.currentTab = .settings
    presentSheet()

    navigation.showOPMLImport()

    #expect(sheet.config == nil)
  }

  @Test("showTagsSettings dismisses sheet even when already on settings tab")
  func showTagsSettingsSameTab() {
    navigation.currentTab = .settings
    presentSheet()

    navigation.showTagsSettings()

    #expect(sheet.config == nil)
  }

  @Test("showSharedUnsavedPodcastSeries dismisses sheet even when already on search tab")
  func showSharedUnsavedPodcastSeriesSameTab() throws {
    let series = UnsavedPodcastSeries(unsavedPodcast: try Create.unsavedPodcast())
    navigation.currentTab = .search
    presentSheet()

    navigation.showSharedUnsavedPodcastSeries(series)

    #expect(sheet.config == nil)
  }

  @Test("showSharedEpisode dismisses sheet even when already on search tab")
  func showSharedEpisodeSameTab() throws {
    let unsavedPodcast = try Create.unsavedPodcast()
    let unsavedEpisode = try Create.unsavedEpisode()
    let series = UnsavedPodcastSeries(
      unsavedPodcast: unsavedPodcast,
      unsavedEpisodes: [unsavedEpisode]
    )
    navigation.currentTab = .search
    presentSheet()

    navigation.showSharedEpisode(
      unsavedPodcastSeries: series,
      unsavedEpisode: unsavedEpisode
    )

    #expect(sheet.config == nil)
  }

  @Test("showUpNext dismisses sheet even when already on upNext tab")
  func showUpNextSameTab() {
    navigation.currentTab = .upNext
    presentSheet()

    navigation.showUpNext()

    #expect(sheet.config == nil)
  }

  @Test("showPodcastList dismisses sheet even when already on podcasts tab")
  func showPodcastListSameTab() {
    navigation.currentTab = .podcasts
    presentSheet()

    navigation.showPodcastList(.subscribed)

    #expect(sheet.config == nil)
  }

  @Test("showPodcast dismisses sheet even when already on podcasts tab")
  func showPodcastSameTab() async throws {
    let podcast = try await Create.podcastEpisode().podcast
    navigation.currentTab = .podcasts
    presentSheet()

    navigation.showPodcast(podcast)

    #expect(sheet.config == nil)
  }

  @Test("showEpisode dismisses sheet even when already on podcasts tab")
  func showEpisodeSameTab() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    navigation.currentTab = .podcasts
    presentSheet()

    navigation.showEpisode(podcastEpisode)

    #expect(sheet.config == nil)
  }

  // MARK: - Dismiss

  @Test("dismiss dismisses an active sheet without mutating the current path")
  func dismissSheet() throws {
    let series = UnsavedPodcastSeries(unsavedPodcast: try Create.unsavedPodcast())
    navigation.currentTab = .search
    navigation.search.path = [.unsavedPodcastSeries(series)]
    presentSheet()

    navigation.dismiss()

    #expect(sheet.config == nil)
    #expect(navigation.search.path == [.unsavedPodcastSeries(series)])
  }

  @Test("dismiss pops the last search destination")
  func dismissSearchDestination() throws {
    let series = UnsavedPodcastSeries(unsavedPodcast: try Create.unsavedPodcast())
    let detailPodcast = try Create.unsavedPodcast(title: "Search Detail")
    navigation.currentTab = .search
    navigation.search.path = [
      .unsavedPodcastSeries(series), .podcast(DisplayedPodcast(detailPodcast)),
    ]

    navigation.dismiss()

    #expect(navigation.search.path == [.unsavedPodcastSeries(series)])
  }

  @Test("dismiss pops episode detail but preserves the smart list destination")
  func dismissEpisodeDestination() async throws {
    let smartList = try #require(try await Container.shared.smartListRepo().fetchAll().first)
    let listedEpisode = ListedEpisode(
      UnsavedPodcastEpisode(
        unsavedPodcast: try Create.unsavedPodcast(title: "Episode Root"),
        unsavedEpisode: try Create.unsavedEpisode(title: "Episode Detail")
      )
    )
    navigation.currentTab = .episodes
    navigation.episodes.path = [
      .smartList(smartList.id), .listedEpisode(listedEpisode),
    ]

    navigation.dismiss()

    #expect(navigation.episodes.path == [.smartList(smartList.id)])
  }

  @Test("dismiss keeps the smart list root destination intact")
  func dismissEpisodeSmartListRootNoOp() async throws {
    let smartList = try #require(try await Container.shared.smartListRepo().fetchAll().first)
    navigation.currentTab = .episodes
    navigation.episodes.path = [.smartList(smartList.id)]

    navigation.dismiss()

    #expect(navigation.episodes.path == [.smartList(smartList.id)])
  }

  @Test("dismiss on the episodes hub is a no-op")
  func dismissEpisodeHubNoOp() {
    navigation.currentTab = .episodes
    navigation.episodes.path = []

    navigation.dismiss()

    #expect(navigation.episodes.path.isEmpty)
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
