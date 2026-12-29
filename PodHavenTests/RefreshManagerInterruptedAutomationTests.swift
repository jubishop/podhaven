// Copyright Justin Bishop, 2026

import FactoryKit
import FactoryTesting
import Foundation
import Testing

@testable import PodHaven

// Each test leaves an earlier launch suspended partway through its automation, as iOS leaves an
// app it later ends, and runs a new launch's managers against the same database.
@Suite("of RefreshManager interrupted automation tests", .container, .timeLimit(.minutes(5)))
@MainActor struct RefreshManagerInterruptedAutomationTests {
  @DynamicInjected(\.bgTaskScheduler) private var bgTaskScheduler
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.cacheManagerSession) private var cacheManagerSession
  @DynamicInjected(\.networkPathMonitor) private var networkPathMonitor
  @DynamicInjected(\.podcastFeedSession) private var podcastFeedSession
  @DynamicInjected(\.refreshManager) private var refreshManager
  @DynamicInjected(\.refreshScheduler) private var refreshScheduler
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.transcriptionQueue) private var transcriptionQueue
  @DynamicInjected(\.userNotificationCenter) private var userNotificationCenter

  private var fakeBGTaskScheduler: FakeBGTaskScheduler { bgTaskScheduler as! FakeBGTaskScheduler }
  private var fakeNetworkPathMonitor: FakeNetworkPathMonitor {
    networkPathMonitor as! FakeNetworkPathMonitor
  }
  private var fakeRepo: FakeRepo { repo as! FakeRepo }
  private var fakeUserNotificationCenter: FakeUserNotificationCenter {
    userNotificationCenter as! FakeUserNotificationCenter
  }

  @Test(
    "the next launch does everything a new episode's settings ask for",
    arguments: [FakeNetworkPath(), FakeNetworkPath(isConstrained: true)]
  )
  func nextLaunchFinishesAutomation(path: FakeNetworkPath) async throws {
    let series = try await insertSeries(cacheAllEpisodes: .save)
    let hold = fakeRepo.seriesFeedUpdateAfterWriteHold
    hold.holdNext()
    let earlierLaunch = refresh(series)
    try await hold.awaitParked()

    relaunch()
    try await runBackgroundRefresh(on: path)

    let newEpisode = try await insertedEpisode(in: series)
    #expect(newEpisode.saveInCache)
    #expect(newEpisode.downloading)
    #expect(startedDownloadCount(for: newEpisode) == 1)
    #expect(transcriptionQueue.episodeIDs == [newEpisode.id])
    #expect(notifiedTitles == [newEpisode.title])

    hold.release()
    try await earlierLaunch.value
  }

  @Test("the next launch repeats nothing the earlier one finished")
  func nextLaunchRepeatsNothingFinished() async throws {
    let series = try await insertSeries(cacheAllEpisodes: .cache)
    let hold = fakeUserNotificationCenter.authorizationStatusHold
    hold.holdNext()
    let earlierLaunch = refresh(series)
    try await hold.awaitParked()

    let newEpisode = try await insertedEpisode(in: series)
    #expect(newEpisode.downloading)
    #expect(transcriptionQueue.episodeIDs == [newEpisode.id])
    let downloadCount = startedDownloadCount(for: newEpisode)
    try await cacheManager.clearCache(for: newEpisode.id)
    try await transcriptionQueue.remove(newEpisode.id)

    relaunch()
    try await runBackgroundRefresh()

    #expect(notifiedTitles == [newEpisode.title])
    #expect(try await repo.episode(newEpisode.id)?.downloading == false)
    #expect(startedDownloadCount(for: newEpisode) == downloadCount)
    #expect(transcriptionQueue.episodeIDs.isEmpty)

    hold.release()
    try await earlierLaunch.value
  }

  @Test("the next launch doesn't repeat a notification that was already scheduled")
  func nextLaunchDoesNotRepeatNotification() async throws {
    let series = try await insertSeries(cacheAllEpisodes: .never)
    try await refresh(series).value
    let newEpisode = try await insertedEpisode(in: series)
    #expect(notifiedTitles == [newEpisode.title])

    relaunch()
    try await runBackgroundRefresh()

    #expect(notifiedTitles == [newEpisode.title])
  }

  @Test("the next launch doesn't repeat a notification scheduled just before the app ended")
  func nextLaunchDoesNotRepeatUnrecordedNotification() async throws {
    let series = try await insertSeries(cacheAllEpisodes: .never)
    let hold = fakeUserNotificationCenter.deliveryHold
    hold.holdNext()
    let earlierLaunch = refresh(series)
    try await hold.awaitParked()
    let newEpisode = try await insertedEpisode(in: series)

    relaunch()
    try await runBackgroundRefresh()

    #expect(notifiedTitles == [newEpisode.title])

    hold.release()
    try await earlierLaunch.value
  }

  @Test(
    "the next launch doesn't announce an episode played since the app ended",
    arguments: [false, true]
  )
  func nextLaunchSkipsPlayedEpisodeNotification(finished: Bool) async throws {
    let series = try await insertSeries(cacheAllEpisodes: .cache)
    let hold = fakeRepo.seriesFeedUpdateAfterWriteHold
    hold.holdNext()
    let earlierLaunch = refresh(series)
    try await hold.awaitParked()
    let newEpisode = try await insertedEpisode(in: series)
    if finished {
      try await repo.markFinished(newEpisode.id)
    } else {
      try await repo.updateCurrentTime(newEpisode.id, currentTime: .seconds(30))
    }

    relaunch()
    try await runBackgroundRefresh()

    #expect(notifiedTitles.isEmpty)
    #expect(startedDownloadCount(for: newEpisode) == 1)

    hold.release()
    try await earlierLaunch.value
  }

  @Test("later launches skip what the podcast's settings no longer ask for")
  func laterLaunchesSkipWhatSettingsNoLongerAskFor() async throws {
    let series = try await insertSeries(cacheAllEpisodes: .save)
    let hold = fakeRepo.seriesFeedUpdateAfterWriteHold
    hold.holdNext()
    let earlierLaunch = refresh(series)
    try await hold.awaitParked()
    try await repo.markUnsubscribed(series.podcast.id)

    relaunch()
    try await runBackgroundRefresh()
    try await repo.markSubscribed(series.podcast.id)
    relaunch()
    await refreshManager.finishInterruptedAutomations()

    let newEpisode = try await insertedEpisode(in: series)
    #expect(!newEpisode.saveInCache)
    #expect(startedDownloadCount(for: newEpisode) == 0)
    #expect(transcriptionQueue.episodeIDs.isEmpty)
    #expect(notifiedTitles.isEmpty)

    hold.release()
    try await earlierLaunch.value
  }

  @Test("finishing an earlier launch's work leaves this launch's running refresh alone")
  func finishingEarlierWorkLeavesRunningRefreshAlone() async throws {
    let series = try await insertSeries(cacheAllEpisodes: .cache)
    let hold = fakeRepo.seriesFeedUpdateAfterWriteHold
    hold.holdNext()
    let runningRefresh = refresh(series)
    try await hold.awaitParked()

    try await runBackgroundRefresh()
    let newEpisode = try await insertedEpisode(in: series)
    #expect(startedDownloadCount(for: newEpisode) == 0)
    #expect(notifiedTitles.isEmpty)

    hold.release()
    try await runningRefresh.value
    #expect(startedDownloadCount(for: newEpisode) == 1)
    #expect(notifiedTitles == [newEpisode.title])
  }

  @Test("the next launch starts a download the earlier one claimed but never started")
  func nextLaunchStartsClaimedDownload() async throws {
    let series = try await insertSeries(cacheAllEpisodes: .cache)
    let hold = fakeRepo.downloadClaimHold
    hold.holdNext()
    let earlierLaunch = refresh(series)
    try await hold.awaitParked()
    let newEpisode = try await insertedEpisode(in: series)
    #expect(newEpisode.downloading)
    #expect(startedDownloadCount(for: newEpisode) == 0)

    relaunch()
    try await runBackgroundRefresh()

    #expect(startedDownloadCount(for: newEpisode) == 1)

    hold.release()
    try await earlierLaunch.value
  }

  @Test("the next launch retries saving an episode after a database error")
  func nextLaunchRetriesFailedSave() async throws {
    let series = try await insertSeries(cacheAllEpisodes: .save)
    fakeRepo.updateSaveInCacheError(TestError.simulatedFailure)
    try await refresh(series).value
    #expect(try await !insertedEpisode(in: series).saveInCache)

    relaunch()
    try await runBackgroundRefresh()

    let newEpisode = try await insertedEpisode(in: series)
    #expect(newEpisode.saveInCache)
    #expect(startedDownloadCount(for: newEpisode) == 1)
    #expect(notifiedTitles == [newEpisode.title])
  }

  // MARK: - Helpers

  private var notifiedTitles: [String] { fakeUserNotificationCenter.addedRequests.map(\.body) }

  private func insertSeries(cacheAllEpisodes: CacheAllEpisodes) async throws -> PodcastSeries {
    await transcriptionQueue.waitUntilLoaded()
    let series = try await NewEpisodeFeed.insertSeries(
      cacheAllEpisodes: cacheAllEpisodes,
      alwaysTranscribeNewEpisodes: true,
      notifyNewEpisodes: true
    )
    await (podcastFeedSession as! FakeDataFetchable)
      .respond(to: series.podcast.feedURL.rawValue, data: NewEpisodeFeed.data)
    return series
  }

  private func refresh(_ series: PodcastSeries) -> Task<Void, any Error> {
    let refreshManager = refreshManager
    return Task { try await refreshManager.refreshSeries(podcast: series.podcast) }
  }

  private func relaunch() {
    Container.shared.cacheManager.reset(.scope)
    Container.shared.refreshManager.reset(.scope)
    Container.shared.transcriptionProcessor.reset(.scope)
    Container.shared.transcriptionQueue.reset(.scope)
    Container.shared.userNotificationManager.reset(.scope)
  }

  private func runBackgroundRefresh(on path: FakeNetworkPath = FakeNetworkPath()) async throws {
    fakeNetworkPathMonitor.withholdInitialPath()
    refreshScheduler.register()
    let identifier = try #require(fakeBGTaskScheduler.submissions.first?.identifier)
    let task = try #require(fakeBGTaskScheduler.launchTask(withIdentifier: identifier))
    try await fakeNetworkPathMonitor.waitForStart()
    fakeNetworkPathMonitor.update(path)
    try await task.completed.wait()
    #expect(task.completionResults == [true])
  }

  private func insertedEpisode(in series: PodcastSeries) async throws -> Episode {
    let storedEpisodeIDs = Set(series.episodes.map(\.id))
    let refreshed = try #require(try await repo.storedSeries(series.podcast.id))
    let inserted = refreshed.episodes.filter { !storedEpisodeIDs.contains($0.id) }
    #expect(inserted.count == 1)
    return try #require(inserted.first)
  }

  private func startedDownloadCount(for episode: Episode) -> Int {
    (cacheManagerSession as! FakeDataFetchable).downloadTasks()
      .count { $0.taskDescription == String(episode.id.rawValue) && $0.isResumed() }
  }
}
