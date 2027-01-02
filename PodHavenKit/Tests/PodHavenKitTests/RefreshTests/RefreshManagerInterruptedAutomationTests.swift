// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Tagged
import Testing

// Each test leaves an earlier launch suspended partway through its automation, as iOS leaves an
// app it later ends, and runs a new launch's managers against the same database.
@Suite("of RefreshManager interrupted automation tests", .container, .timeLimit(.minutes(5)))
@MainActor struct RefreshManagerInterruptedAutomationTests {
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.refreshManager) private var refreshManager
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.transcriptionQueue) private var transcriptionQueue
  @DynamicInjected(\.fakeRepo) private var fakeRepo
  @DynamicInjected(\.fakeUserNotificationCenter) private var notificationCenter

  @Test(
    "the next launch does everything a new episode's settings ask for",
    arguments: [FakeNetworkPath(), FakeNetworkPath(isConstrained: true)]
  )
  func nextLaunchFinishesAutomation(path: FakeNetworkPath) async throws {
    let series = try await RefreshHelpers.insertSeries(cacheAllEpisodes: .save)
    let hold = fakeRepo.seriesFeedUpdateAfterWriteHold
    hold.holdNext()
    let earlierLaunch = RefreshHelpers.refresh(series)
    try await hold.awaitParked()

    RefreshHelpers.relaunch()
    try await RefreshHelpers.runBackgroundRefresh(on: path)

    let newEpisode = try await RefreshHelpers.insertedEpisode(in: series)
    #expect(newEpisode.saveInCache)
    #expect(newEpisode.downloading)
    #expect(RefreshHelpers.startedDownloadCount(for: newEpisode) == 1)
    #expect(transcriptionQueue.episodeIDs == [newEpisode.id])
    #expect(notificationCenter.addedRequests.map(\.body) == [newEpisode.title])

    hold.release()
    try await earlierLaunch.value
  }

  @Test("the next launch repeats nothing the earlier one finished")
  func nextLaunchRepeatsNothingFinished() async throws {
    let series = try await RefreshHelpers.insertSeries(cacheAllEpisodes: .cache)
    let hold = notificationCenter.authorizationStatusHold
    hold.holdNext()
    let earlierLaunch = RefreshHelpers.refresh(series)
    try await hold.awaitParked()

    let newEpisode = try await RefreshHelpers.insertedEpisode(in: series)
    #expect(newEpisode.downloading)
    #expect(transcriptionQueue.episodeIDs == [newEpisode.id])
    let downloadCount = RefreshHelpers.startedDownloadCount(for: newEpisode)
    try await cacheManager.clearCache(for: newEpisode.id)
    try await transcriptionQueue.remove(newEpisode.id)

    RefreshHelpers.relaunch()
    try await RefreshHelpers.runBackgroundRefresh()

    #expect(notificationCenter.addedRequests.map(\.body) == [newEpisode.title])
    #expect(try await repo.episode(newEpisode.id)?.downloading == false)
    #expect(RefreshHelpers.startedDownloadCount(for: newEpisode) == downloadCount)
    #expect(transcriptionQueue.episodeIDs.isEmpty)

    hold.release()
    try await earlierLaunch.value
  }

  @Test("the next launch doesn't repeat a notification that was already scheduled")
  func nextLaunchDoesNotRepeatNotification() async throws {
    let series = try await RefreshHelpers.insertSeries(cacheAllEpisodes: .never)
    try await RefreshHelpers.refresh(series).value
    let newEpisode = try await RefreshHelpers.insertedEpisode(in: series)
    #expect(notificationCenter.addedRequests.map(\.body) == [newEpisode.title])

    // A notification still on screen would stop a repeat by itself.
    notificationCenter.clearDelivered()
    RefreshHelpers.relaunch()
    try await RefreshHelpers.runBackgroundRefresh()

    #expect(notificationCenter.addedRequests.map(\.body) == [newEpisode.title])
  }

  @Test("later launches skip what the podcast's settings no longer ask for")
  func laterLaunchesSkipWhatSettingsNoLongerAskFor() async throws {
    let series = try await RefreshHelpers.insertSeries(cacheAllEpisodes: .save)
    let hold = fakeRepo.seriesFeedUpdateAfterWriteHold
    hold.holdNext()
    let earlierLaunch = RefreshHelpers.refresh(series)
    try await hold.awaitParked()
    try await repo.markUnsubscribed(series.podcast.id)

    RefreshHelpers.relaunch()
    try await RefreshHelpers.runBackgroundRefresh()
    try await repo.markSubscribed(series.podcast.id)
    RefreshHelpers.relaunch()
    await refreshManager.finishInterruptedAutomations()

    let newEpisode = try await RefreshHelpers.insertedEpisode(in: series)
    #expect(!newEpisode.saveInCache)
    #expect(RefreshHelpers.startedDownloadCount(for: newEpisode) == 0)
    #expect(transcriptionQueue.episodeIDs.isEmpty)
    #expect(notificationCenter.addedRequests.isEmpty)

    hold.release()
    try await earlierLaunch.value
  }

  @Test("finishing an earlier launch's work leaves this launch's running refresh alone")
  func finishingEarlierWorkLeavesRunningRefreshAlone() async throws {
    let series = try await RefreshHelpers.insertSeries(cacheAllEpisodes: .cache)
    let hold = fakeRepo.seriesFeedUpdateAfterWriteHold
    hold.holdNext()
    let runningRefresh = RefreshHelpers.refresh(series)
    try await hold.awaitParked()

    try await RefreshHelpers.runBackgroundRefresh()
    let newEpisode = try await RefreshHelpers.insertedEpisode(in: series)
    #expect(RefreshHelpers.startedDownloadCount(for: newEpisode) == 0)
    #expect(notificationCenter.addedRequests.isEmpty)

    hold.release()
    try await runningRefresh.value
    #expect(RefreshHelpers.startedDownloadCount(for: newEpisode) == 1)
    #expect(notificationCenter.addedRequests.map(\.body) == [newEpisode.title])
  }

  @Test("the next launch starts a download the earlier one claimed but never started")
  func nextLaunchStartsClaimedDownload() async throws {
    let series = try await RefreshHelpers.insertSeries(cacheAllEpisodes: .cache)
    let hold = fakeRepo.downloadClaimHold
    hold.holdNext()
    let earlierLaunch = RefreshHelpers.refresh(series)
    try await hold.awaitParked()
    let newEpisode = try await RefreshHelpers.insertedEpisode(in: series)
    #expect(newEpisode.downloading)
    #expect(RefreshHelpers.startedDownloadCount(for: newEpisode) == 0)

    RefreshHelpers.relaunch()
    try await RefreshHelpers.runBackgroundRefresh()

    #expect(RefreshHelpers.startedDownloadCount(for: newEpisode) == 1)

    hold.release()
    try await earlierLaunch.value
  }

  @Test("the next launch retries saving an episode after a database error")
  func nextLaunchRetriesFailedSave() async throws {
    let series = try await RefreshHelpers.insertSeries(cacheAllEpisodes: .save)
    fakeRepo.updateSaveInCacheError(TestError.simulatedFailure)
    try await RefreshHelpers.refresh(series).value
    #expect(try await !RefreshHelpers.insertedEpisode(in: series).saveInCache)

    notificationCenter.clearDelivered()
    RefreshHelpers.relaunch()
    try await RefreshHelpers.runBackgroundRefresh()

    let newEpisode = try await RefreshHelpers.insertedEpisode(in: series)
    #expect(newEpisode.saveInCache)
    #expect(RefreshHelpers.startedDownloadCount(for: newEpisode) == 1)
    #expect(notificationCenter.addedRequests.map(\.body) == [newEpisode.title])
  }
}
