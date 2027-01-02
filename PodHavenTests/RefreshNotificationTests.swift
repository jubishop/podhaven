// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

// What the app decides about a notification that a refresh asks for, in a launch that finishes an
// earlier one's automation.
@Suite("of notifications for a refresh's new episodes", .container, .timeLimit(.minutes(5)))
@MainActor struct RefreshNotificationTests {
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.fakeRepo) private var fakeRepo
  @DynamicInjected(\.fakeUserNotificationCenter) private var fakeUserNotificationCenter

  @Test("the next launch doesn't repeat a notification scheduled just before the app ended")
  func nextLaunchDoesNotRepeatUnrecordedNotification() async throws {
    let series = try await RefreshHelpers.insertSeries(cacheAllEpisodes: .never)
    let hold = fakeUserNotificationCenter.deliveryHold
    hold.holdNext()
    let earlierLaunch = RefreshHelpers.refresh(series)
    try await hold.awaitParked()
    let newEpisode = try await RefreshHelpers.insertedEpisode(in: series)

    RefreshHelpers.relaunch()
    Container.shared.userNotificationManager.reset(.scope)
    try await RefreshHelpers.runBackgroundRefresh()

    #expect(notifiedTitles == [newEpisode.title])

    hold.release()
    try await earlierLaunch.value
  }

  @Test(
    "the next launch doesn't announce an episode played since the app ended",
    arguments: [false, true]
  )
  func nextLaunchSkipsPlayedEpisodeNotification(finished: Bool) async throws {
    let series = try await RefreshHelpers.insertSeries(cacheAllEpisodes: .cache)
    let hold = fakeRepo.seriesFeedUpdateAfterWriteHold
    hold.holdNext()
    let earlierLaunch = RefreshHelpers.refresh(series)
    try await hold.awaitParked()
    let newEpisode = try await RefreshHelpers.insertedEpisode(in: series)
    if finished {
      try await repo.markFinished(newEpisode.id)
    } else {
      try await repo.updateCurrentTime(newEpisode.id, currentTime: .seconds(30))
    }

    RefreshHelpers.relaunch()
    Container.shared.userNotificationManager.reset(.scope)
    try await RefreshHelpers.runBackgroundRefresh()

    #expect(notifiedTitles.isEmpty)
    #expect(RefreshHelpers.startedDownloadCount(for: newEpisode) == 1)

    hold.release()
    try await earlierLaunch.value
  }

  private var notifiedTitles: [String] { fakeUserNotificationCenter.addedRequests.map(\.body) }
}
