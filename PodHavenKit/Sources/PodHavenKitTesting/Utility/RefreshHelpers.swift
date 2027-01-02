// Copyright Justin Bishop, 2027

import FactoryKit
public import PodHavenData
import PodHavenKit
import Tagged
import Testing

// Leaves one launch's refresh of a feed's new episode unfinished, and runs the next launch's
// against the same database.
public enum RefreshHelpers {
  public static func insertSeries(cacheAllEpisodes: CacheAllEpisodes) async throws
    -> PodcastSeries
  {
    await Container.shared.transcriptionQueue().waitUntilLoaded()
    let series = try await NewEpisodeFeed.insertSeries(
      cacheAllEpisodes: cacheAllEpisodes,
      alwaysTranscribeNewEpisodes: true,
      notifyNewEpisodes: true
    )
    await Container.shared.fakePodcastFeedSession()
      .respond(to: series.podcast.feedURL.rawValue, data: NewEpisodeFeed.data)
    return series
  }

  public static func refresh(_ series: PodcastSeries) -> Task<Void, any Error> {
    let refreshManager = Container.shared.refreshManager()
    return Task { try await refreshManager.refreshSeries(podcast: series.podcast) }
  }

  public static func relaunch() {
    Container.shared.cacheManager.reset(.scope)
    Container.shared.refreshManager.reset(.scope)
    Container.shared.transcriptionProcessor.reset(.scope)
    Container.shared.transcriptionQueue.reset(.scope)
    Container.shared.userNotificationManager.reset(.scope)
  }

  public static func runBackgroundRefresh(
    on path: FakeNetworkPath = FakeNetworkPath()
  ) async throws {
    let bgTaskScheduler = Container.shared.fakeBGTaskScheduler()
    let networkPathMonitor = Container.shared.fakeNetworkPathMonitor()
    networkPathMonitor.withholdInitialPath()
    Container.shared.refreshScheduler().register()
    let identifier = try #require(bgTaskScheduler.submissions.first?.identifier)
    let task = try #require(bgTaskScheduler.launchTask(withIdentifier: identifier))
    try await networkPathMonitor.waitForStart()
    networkPathMonitor.update(path)
    try await task.completed.wait()
    #expect(task.completionResults == [true])
  }

  public static func insertedEpisode(in series: PodcastSeries) async throws -> Episode {
    let storedEpisodeIDs = Set(series.episodes.map(\.id))
    let refreshed = try #require(
      try await Container.shared.repo().storedSeries(series.podcast.id)
    )
    let inserted = refreshed.episodes.filter { !storedEpisodeIDs.contains($0.id) }
    #expect(inserted.count == 1)
    return try #require(inserted.first)
  }

  public static func startedDownloadCount(for episode: Episode) -> Int {
    Container.shared.fakeCacheManagerSession().downloadTasks()
      .count { $0.taskDescription == String(episode.id.rawValue) && $0.isResumed() }
  }
}
