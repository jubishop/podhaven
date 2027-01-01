// Copyright Justin Bishop, 2025

import FactoryKit
import FactoryTesting
import Foundation
import SwiftUI
import Testing
import UIKit
import UserNotifications

@testable import PodHaven

@Suite("of UserNotificationManager tests", .container, .timeLimit(.minutes(5)))
actor UserNotificationManagerTests {
  @DynamicInjected(\.userNotificationCenter) private var userNotificationCenter
  @DynamicInjected(\.userNotificationManager) private var userNotificationManager
  @DynamicInjected(\.repo) private var repo

  var fakeCenter: FakeUserNotificationCenter {
    userNotificationCenter as! FakeUserNotificationCenter
  }

  // MARK: - Initialize

  @Test("initialize refreshes authorization status from center")
  func initializeRefreshesAuthorizationStatus() async {
    fakeCenter.setAuthorizationStatus(.denied)

    await userNotificationManager.initialize()

    #expect(userNotificationManager.authorizationStatus == .denied)
  }

  @Test("no permission prompt applies before the first status arrives")
  func noPromptAppliesBeforeFirstStatus() async throws {
    fakeCenter.setAuthorizationStatus(.authorized)
    let hold = fakeCenter.authorizationStatusHold
    hold.hold()
    defer { hold.release() }
    let manager = userNotificationManager

    let launch = Task { await manager.initialize() }
    try await hold.awaitParked()
    #expect(!manager.isNotDetermined)
    #expect(!manager.isDenied)
    #expect(!manager.isAuthorized)

    hold.release()
    try await launch.valueUnlessCancelled()
    #expect(manager.isAuthorized)
  }

  // MARK: - Refresh Authorization Status

  @Test("a late answer to an earlier check doesn't replace a later check's status")
  func lateAnswerDoesNotReplaceNewerStatus() async throws {
    fakeCenter.setAuthorizationStatus(.notDetermined)
    let hold = fakeCenter.authorizationStatusHold
    hold.holdNext()
    defer { hold.release() }
    let manager = userNotificationManager

    let launch = Task { await manager.initialize() }
    try await hold.awaitParked()
    fakeCenter.setAuthorizationStatus(.authorized)
    await manager.refreshAuthorizationStatus()
    #expect(manager.authorizationStatus == .authorized)

    hold.release()
    try await launch.valueUnlessCancelled()
    #expect(manager.authorizationStatus == .authorized)
  }

  @Test("refreshAuthorizationStatus updates status from center")
  func refreshAuthorizationStatusUpdatesFromCenter() async {
    fakeCenter.setAuthorizationStatus(.authorized)

    await userNotificationManager.refreshAuthorizationStatus()

    #expect(userNotificationManager.authorizationStatus == .authorized)
  }

  @Test("refreshAuthorizationStatus notifies observers when the status changes")
  func refreshAuthorizationStatusNotifiesObservers() async {
    let (changes, continuation) = AsyncStream.makeStream(of: Void.self)
    withObservationTracking {
      _ = userNotificationManager.isAuthorized
    } onChange: {
      continuation.yield()
      continuation.finish()
    }

    fakeCenter.setAuthorizationStatus(.denied)
    await userNotificationManager.refreshAuthorizationStatus()

    var iterator = changes.makeAsyncIterator()
    #expect(await iterator.next() != nil)
  }

  // MARK: - Handle Scene Phase Change

  @Test("handleScenePhaseChange refreshes status when active")
  func handleScenePhaseChangeRefreshesWhenActive() async {
    fakeCenter.setAuthorizationStatus(.provisional)

    await userNotificationManager.handleScenePhaseChange(to: .active)

    #expect(userNotificationManager.authorizationStatus == .provisional)
  }

  @Test("handleScenePhaseChange does nothing when inactive")
  func handleScenePhaseChangeDoesNothingWhenInactive() async {
    fakeCenter.setAuthorizationStatus(.denied)
    await userNotificationManager.refreshAuthorizationStatus()
    #expect(userNotificationManager.authorizationStatus == .denied)

    fakeCenter.setAuthorizationStatus(.authorized)
    await userNotificationManager.handleScenePhaseChange(to: .inactive)

    #expect(userNotificationManager.authorizationStatus == .denied)
  }

  @Test("handleScenePhaseChange does nothing when background")
  func handleScenePhaseChangeDoesNothingWhenBackground() async {
    fakeCenter.setAuthorizationStatus(.denied)
    await userNotificationManager.refreshAuthorizationStatus()

    fakeCenter.setAuthorizationStatus(.authorized)
    await userNotificationManager.handleScenePhaseChange(to: .background)

    #expect(userNotificationManager.authorizationStatus == .denied)
  }

  // MARK: - Computed Properties

  @Test("isAuthorized returns true for authorized status")
  func isAuthorizedReturnsTrueForAuthorized() async {
    fakeCenter.setAuthorizationStatus(.authorized)
    await userNotificationManager.refreshAuthorizationStatus()

    #expect(userNotificationManager.isAuthorized == true)
  }

  @Test("isAuthorized returns true for provisional status")
  func isAuthorizedReturnsTrueForProvisional() async {
    fakeCenter.setAuthorizationStatus(.provisional)
    await userNotificationManager.refreshAuthorizationStatus()

    #expect(userNotificationManager.isAuthorized == true)
  }

  @Test("isAuthorized returns true for ephemeral status")
  func isAuthorizedReturnsTrueForEphemeral() async {
    fakeCenter.setAuthorizationStatus(.ephemeral)
    await userNotificationManager.refreshAuthorizationStatus()

    #expect(userNotificationManager.isAuthorized == true)
  }

  @Test("isAuthorized returns false for denied status")
  func isAuthorizedReturnsFalseForDenied() async {
    fakeCenter.setAuthorizationStatus(.denied)
    await userNotificationManager.refreshAuthorizationStatus()

    #expect(userNotificationManager.isAuthorized == false)
  }

  @Test("isAuthorized returns false for notDetermined status")
  func isAuthorizedReturnsFalseForNotDetermined() async {
    fakeCenter.setAuthorizationStatus(.notDetermined)
    await userNotificationManager.refreshAuthorizationStatus()

    #expect(userNotificationManager.isAuthorized == false)
  }

  @Test("isDenied returns true only for denied status")
  func isDeniedReturnsTrueOnlyForDenied() async {
    fakeCenter.setAuthorizationStatus(.denied)
    await userNotificationManager.refreshAuthorizationStatus()

    #expect(userNotificationManager.isDenied == true)

    fakeCenter.setAuthorizationStatus(.authorized)
    await userNotificationManager.refreshAuthorizationStatus()

    #expect(userNotificationManager.isDenied == false)
  }

  @Test("isNotDetermined returns true only for notDetermined status")
  func isNotDeterminedReturnsTrueOnlyForNotDetermined() async {
    fakeCenter.setAuthorizationStatus(.notDetermined)
    await userNotificationManager.refreshAuthorizationStatus()

    #expect(userNotificationManager.isNotDetermined == true)

    fakeCenter.setAuthorizationStatus(.authorized)
    await userNotificationManager.refreshAuthorizationStatus()

    #expect(userNotificationManager.isNotDetermined == false)
  }

  // MARK: - Request Authorization If Needed

  @Test("requestAuthorizationIfNeeded returns true when already authorized")
  func requestAuthorizationIfNeededReturnsTrueWhenAuthorized() async {
    fakeCenter.setAuthorizationStatus(.authorized)

    let result = await userNotificationManager.requestAuthorizationIfNeeded()

    #expect(result == true)
    #expect(fakeCenter.requestAuthorizationCalls.isEmpty)
  }

  @Test("requestAuthorizationIfNeeded returns true when provisional")
  func requestAuthorizationIfNeededReturnsTrueWhenProvisional() async {
    fakeCenter.setAuthorizationStatus(.provisional)

    let result = await userNotificationManager.requestAuthorizationIfNeeded()

    #expect(result == true)
    #expect(fakeCenter.requestAuthorizationCalls.isEmpty)
  }

  @Test("requestAuthorizationIfNeeded returns false when denied")
  func requestAuthorizationIfNeededReturnsFalseWhenDenied() async {
    fakeCenter.setAuthorizationStatus(.denied)

    let result = await userNotificationManager.requestAuthorizationIfNeeded()

    #expect(result == false)
    #expect(fakeCenter.requestAuthorizationCalls.isEmpty)
  }

  @Test("requestAuthorizationIfNeeded requests authorization when not determined")
  func requestAuthorizationIfNeededRequestsWhenNotDetermined() async {
    fakeCenter.setAuthorizationStatus(.notDetermined)
    fakeCenter.setRequestAuthorizationResult(true)

    let result = await userNotificationManager.requestAuthorizationIfNeeded()

    #expect(result == true)
    #expect(fakeCenter.requestAuthorizationCalls.count == 1)
    #expect(fakeCenter.requestAuthorizationCalls.first == [.alert, .sound, .badge])
  }

  @Test("requestAuthorizationIfNeeded returns false when authorization denied by user")
  func requestAuthorizationIfNeededReturnsFalseWhenUserDenies() async {
    fakeCenter.setAuthorizationStatus(.notDetermined)
    fakeCenter.setRequestAuthorizationResult(false)

    let result = await userNotificationManager.requestAuthorizationIfNeeded()

    #expect(result == false)
    #expect(fakeCenter.requestAuthorizationCalls.count == 1)
  }

  @Test("requestAuthorizationIfNeeded returns false when authorization throws error")
  func requestAuthorizationIfNeededReturnsFalseOnError() async {
    fakeCenter.setAuthorizationStatus(.notDetermined)
    fakeCenter.setRequestAuthorizationError(TestError.notificationAuthorizationFailed)

    let result = await userNotificationManager.requestAuthorizationIfNeeded()

    #expect(result == false)
    #expect(fakeCenter.requestAuthorizationCalls.count == 1)
  }

  // MARK: - Schedule New Episode Notification

  @Test("scheduleNewEpisodeNotification does nothing with empty episodes")
  func scheduleNewEpisodeNotificationSkipsEmptyEpisodes() async throws {
    let podcast = try await Create.podcast()
    fakeCenter.setAuthorizationStatus(.authorized)

    await userNotificationManager.scheduleNewEpisodeNotification(
      podcast: podcast,
      episodes: []
    )

    #expect(fakeCenter.addedRequests.isEmpty)
  }

  @Test("scheduleNewEpisodeNotification does nothing when not authorized")
  func scheduleNewEpisodeNotificationSkipsWhenNotAuthorized() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    fakeCenter.setAuthorizationStatus(.denied)

    await userNotificationManager.scheduleNewEpisodeNotification(
      podcast: podcastEpisode.podcast,
      episodes: [podcastEpisode.episode]
    )

    #expect(fakeCenter.addedRequests.isEmpty)
  }

  @Test("scheduleNewEpisodeNotification waits for a status that hasn't arrived since launch")
  func scheduleNewEpisodeNotificationWaitsForFirstStatus() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    fakeCenter.setAuthorizationStatus(.authorized)
    let hold = fakeCenter.authorizationStatusHold
    hold.hold()
    defer { hold.release() }
    let manager = userNotificationManager

    let launch = Task { await manager.initialize() }
    let schedule = Task {
      await manager.scheduleNewEpisodeNotification(
        podcast: podcastEpisode.podcast,
        episodes: [podcastEpisode.episode]
      )
    }
    try await hold.awaitParked(count: 2)
    #expect(fakeCenter.addedRequests.isEmpty)

    hold.release()
    try await launch.valueUnlessCancelled()
    try await schedule.valueUnlessCancelled()
    #expect(fakeCenter.addedRequests.count == 1)
  }

  @Test("scheduleNewEpisodeNotification uses episode title for single episode")
  func scheduleNewEpisodeNotificationUsesSingleEpisodeTitle() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    fakeCenter.setAuthorizationStatus(.authorized)

    await userNotificationManager.scheduleNewEpisodeNotification(
      podcast: podcastEpisode.podcast,
      episodes: [podcastEpisode.episode]
    )

    #expect(fakeCenter.addedRequests.count == 1)
    let request = try #require(fakeCenter.addedRequests.first)
    #expect(request.title == podcastEpisode.podcast.title)
    #expect(request.body == podcastEpisode.episode.title)
    #expect(request.hasSound == true)
  }

  @Test("scheduleNewEpisodeNotification includes episode deep-link URL for single episode")
  func scheduleNewEpisodeNotificationIncludesEpisodeURL() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    fakeCenter.setAuthorizationStatus(.authorized)

    await userNotificationManager.scheduleNewEpisodeNotification(
      podcast: podcastEpisode.podcast,
      episodes: [podcastEpisode.episode]
    )

    let request = try #require(fakeCenter.addedRequests.first)
    #expect(
      request.urlString
        == "podhaven://notification/episode/\(podcastEpisode.episode.id.rawValue)"
    )
  }

  @Test("scheduleNewEpisodeNotification includes podcast deep-link URL for multiple episodes")
  func scheduleNewEpisodeNotificationIncludesPodcastURL() async throws {
    let repo = Container.shared.repo()
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [
          try Create.unsavedEpisode(),
          try Create.unsavedEpisode(),
        ]
      )
    )
    fakeCenter.setAuthorizationStatus(.authorized)

    await userNotificationManager.scheduleNewEpisodeNotification(
      podcast: podcastSeries.podcast,
      episodes: Array(podcastSeries.episodes)
    )

    let request = try #require(fakeCenter.addedRequests.first)
    #expect(
      request.urlString
        == "podhaven://notification/podcast/\(podcastSeries.podcast.id.rawValue)"
    )
  }

  @Test("scheduleNewEpisodeNotification uses episode count for multiple episodes")
  func scheduleNewEpisodeNotificationUsesCountForMultipleEpisodes() async throws {
    let repo = Container.shared.repo()
    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [
          try Create.unsavedEpisode(),
          try Create.unsavedEpisode(),
          try Create.unsavedEpisode(),
        ]
      )
    )
    fakeCenter.setAuthorizationStatus(.authorized)

    await userNotificationManager.scheduleNewEpisodeNotification(
      podcast: podcastSeries.podcast,
      episodes: Array(podcastSeries.episodes)
    )

    #expect(fakeCenter.addedRequests.count == 1)
    let request = try #require(fakeCenter.addedRequests.first)
    #expect(request.title == podcastSeries.podcast.title)
    #expect(request.body == "3 new episodes available")
    #expect(request.hasSound == true)
  }

  @Test("scheduleNewEpisodeNotification removes its staged image when the system rejects it")
  func scheduleNewEpisodeNotificationRemovesRejectedImage() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
      .image { context in
        UIColor.systemTeal.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
      }
    Container.shared.fakeDataLoader()
      .respond(to: podcastEpisode.podcast.image, data: try #require(image.pngData()))
    fakeCenter.setAuthorizationStatus(.authorized)
    fakeCenter.setAddError(TestError.simulatedFailure)

    await userNotificationManager.scheduleNewEpisodeNotification(
      podcast: podcastEpisode.podcast,
      episodes: [podcastEpisode.episode]
    )

    let request = try #require(fakeCenter.addedRequests.first)
    let stagedImage = try #require(request.attachmentURLs.first)
    #expect(!Container.shared.fileManager().fileExists(at: stagedImage))
  }
}
