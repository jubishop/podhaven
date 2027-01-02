// Copyright Justin Bishop, 2025

import FactoryKit
public import Foundation
import GRDB
import IdentifiedCollections
public import PodHavenData
import PodHavenKit
public import Tagged
import Testing

public enum CacheHelpers {
  private static var cacheManager: CacheManager { Container.shared.cacheManager() }
  private static var cacheBackgroundDelegate: CacheBackgroundDelegate {
    Container.shared.cacheBackgroundDelegate()
  }
  private static var sharedState: SharedState { Container.shared.sharedState() }
  private static var queue: any Queueing { Container.shared.queue() }
  private static var repo: any Databasing { Container.shared.repo() }

  private static var fileManager: FakeFileManager {
    Container.shared.fakeFileManager()
  }
  private static var session: FakeDataFetchable {
    Container.shared.fakeCacheManagerSession()
  }

  // MARK: - Queue Manipulation

  @discardableResult
  public static func unshiftToQueue(_ episodeID: Episode.ID) async throws
    -> URLSessionDownloadTask.ID
  {
    try await queue.unshift(episodeID)
    try await waitForDownloading(episodeID)
    let taskID = try await waitForDownloadTask(episodeID)
    try await waitForResumed(taskID)
    return taskID
  }

  // MARK: - CacheManager Functions

  @discardableResult
  public static func downloadToCache(_ episodeID: Episode.ID) async throws
    -> URLSessionDownloadTask.ID
  {
    let taskID = try #require(try await cacheManager.downloadToCache(for: episodeID))
    try await waitForResumed(taskID)
    try await waitForDownloading(episodeID)
    return taskID
  }

  // MARK: - Episode Status

  @discardableResult
  public static func waitForCached(_ episodeID: Episode.ID) async throws -> CachedURL {
    let cachedURLs = Container.shared.appDB().reader
      .observe { db in
        try Episode.fetchOne(db, key: episodeID)?.cachedURL
      }
    for try await url in cachedURLs {
      if let url { return url }
    }
    throw CancellationError()
  }

  public static func waitForNotCached(_ episodeID: Episode.ID) async throws {
    try await Wait.until(
      {
        let episode: Episode = try #require(try await repo.episode(episodeID))
        return episode.cacheStatus != .cached
      },
      { "Episode \(episodeID) is still cached" }
    )
  }

  public static func waitForDownloading(_ episodeID: Episode.ID) async throws {
    try await Wait.until(
      {
        let episode: Episode = try #require(try await repo.episode(episodeID))
        return episode.downloading
      },
      { "Episode \(episodeID) is not downloading" }
    )
  }

  public static func waitForNotDownloading(_ episodeID: Episode.ID) async throws {
    try await Wait.until(
      {
        let episode: Episode = try #require(try await repo.episode(episodeID))
        return !episode.downloading
      },
      { "Episode \(episodeID) is still downloading" }
    )
  }

  // Nothing signals that a caller is waiting for a starting download, so give one that wrongly
  // clears the row time to do it.
  public static func allowTimeToClearDownloading(_ episodeID: Episode.ID) async throws {
    do {
      try await Wait.until(
        maxAttempts: 50,
        countLatePolls: true,
        delay: .milliseconds(5),
        { try await repo.episode(episodeID)?.downloading == false },
        { "Episode \(episodeID) is still downloading" }
      )
    } catch WaitError.conditionUnmet {
      // The timeout is the expected path.
    }
  }

  // The taskID is no longer persisted, so we look up the live download
  // task in the fake session by its taskDescription (the episode id).
  @discardableResult
  public static func waitForDownloadTask(_ episodeID: Episode.ID) async throws
    -> URLSessionDownloadTask.ID
  {
    let description = String(episodeID.rawValue)
    return try await Wait.forValue(
      {
        session.downloadTasks().first(where: { $0.taskDescription == description })?.taskID
      }
    )
  }

  // MARK: - Task Status

  public static func waitForResumed(_ taskID: URLSessionDownloadTask.ID) async throws {
    try await Wait.until(
      {
        session.downloadTasks()[id: taskID]?.isResumed() == true
      },
      { "Task \(taskID) is not resumed" }
    )
  }

  // Awaits the cancellation instead of a poll budget, so callers need a time limit.
  public static func awaitCancelled(_ taskID: URLSessionDownloadTask.ID) async throws {
    let task = try #require(session.downloadTasks()[id: taskID])
    try await task.cancelledLatch.wait()
  }

  // MARK: - Progress Status

  public static func waitForProgress(_ episodeID: Episode.ID, progress: Double?) async throws {
    try await Wait.until(
      { sharedState.downloadProgress[episodeID] == progress },
      { "Progress for Episode \(episodeID) never become \(String(describing: progress))" }
    )
  }

  // MARK: - File Status

  public static func waitForCachedFile(_ cachedURL: CachedURL) async throws {
    try await Wait.until(
      { fileManager.fileExists(at: cachedURL.rawValue) },
      { "Cached file: \(cachedURL) does not exist on disk" }
    )
  }

  public static func waitForCachedFileRemoved(_ cachedURL: CachedURL) async throws {
    try await Wait.until(
      { !fileManager.fileExists(at: cachedURL.rawValue) },
      { "Cached file: \(cachedURL) still exists on disk" }
    )
  }

  public static func waitForFileRemoved(_ fileURL: URL) async throws {
    try await Wait.until(
      { !fileManager.fileExists(at: fileURL) },
      { "File: \(fileURL) still exists on disk" }
    )
  }

  // MARK: - Data Generation

  public static func cachedFileData(for cachedURL: CachedURL) async throws -> Data {
    try await fileManager.readData(from: cachedURL.rawValue)
  }

  public static func createCachedEpisode(
    title: String = String.random(),
    cachedFilename: String = "\(UUID().uuidString).mp3",
    dataSize: Int = 1024 * 1024,  // 1 MB default
    finishDate: Date? = nil,
    pubDate: Date? = nil,
    saveInCache: Bool = false,
    downloadDate: Date? = nil,
    publisherTranscriptReferences: [PublisherTranscriptReference] = []
  ) async throws -> Episode {
    let unsavedPodcast = try Create.unsavedPodcast()
    let unsavedEpisode = try Create.unsavedEpisode(
      title: title,
      pubDate: pubDate,
      finishDate: finishDate,
      cachedFilename: cachedFilename,
      saveInCache: saveInCache,
      publisherTranscriptReferences: publisherTranscriptReferences
    )

    let podcastSeries = try await repo.insertSeries(
      UnsavedPodcastSeries(unsavedPodcast: unsavedPodcast, unsavedEpisodes: [unsavedEpisode])
    )

    let episode = try #require(podcastSeries.episodes.first)

    // Write fake file to simulate cached episode
    if let cachedURL = episode.cachedURL {
      let data = Data(count: dataSize)
      try await fileManager.writeData(data, to: cachedURL.rawValue)
      if let downloadDate {
        fileManager.setAddedToDirectoryDate(downloadDate, for: cachedURL.rawValue)
      }
    }

    return episode
  }

  // MARK: - Background Download Simulation

  // Returns where the delegate staged the downloaded file.
  @discardableResult
  public static func simulateBackgroundFinish(
    _ taskID: URLSessionDownloadTask.ID,
    data: Data = Data.random()
  ) async throws -> URL {
    let fileURL = TestFiles.uniqueURL()
    try await fileManager.writeData(data, to: fileURL)

    try await session.finishDownload(
      taskID: taskID,
      didFinishDownloadingTo: fileURL
    )

    return try #require(fileManager.destination(ofMovedItem: fileURL))
  }

  public static func simulateBackgroundFailure(
    _ taskID: URLSessionDownloadTask.ID,
    error: any Error = NSError(domain: "Test", code: -1)
  ) async throws {
    try await session.failDownload(
      taskID: taskID,
      error: error
    )
  }
}
