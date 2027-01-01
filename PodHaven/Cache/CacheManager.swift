// Copyright Justin Bishop, 2025

import AVFoundation
import Combine
import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import Logging
import Nuke
import PodHavenKit
import Tagged
import UIKit

extension Container {
  var cacheManagerSession: Factory<any DataFetchable> {
    Factory(self) {
      let config = URLSessionConfiguration.background(
        withIdentifier: AppInfo.bundleIdentifier + ".cache.bg"
      )
      config.sessionSendsLaunchEvents = true
      config.allowsCellularAccess = true
      config.waitsForConnectivity = true
      config.isDiscretionary = false
      config.httpMaximumConnectionsPerHost = 4
      // Abandon downloads that never finish in bounded time, below the
      // framework's week-scale default. The resource timer also counts time
      // spent waiting for connectivity, so leave headroom for offline
      // stretches; force-quit leaks are cleared by reconcileStaleDownloads().
      config.timeoutIntervalForResource = 3 * 24 * 60 * 60
      return URLSession(
        configuration: config,
        delegate: self.cacheBackgroundDelegate(),
        delegateQueue: nil
      )
    }
    .scope(.cached)
  }

  var cacheManager: Factory<CacheManager> {
    Factory(self) { CacheManager() }.scope(.cached)
  }
}

struct CacheDownloadAttempt: Hashable, Sendable {
  let episodeID: Episode.ID
  let taskID: URLSessionDownloadTask.ID
}

struct CacheManager {
  private struct DownloadRegistry {
    var activeAttempts: [Episode.ID: CacheDownloadAttempt] = [:]
    var invalidatedEpisodeIDs: Set<Episode.ID> = []
  }

  @DynamicInjected(\.cacheManagerSession) private var cacheManagerSession
  @DynamicInjected(\.dateProvider) private var dateProvider
  @DynamicInjected(\.longLivedTasks) private var longLivedTasks
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sharedState) private var sharedState

  private var alert: Alert { get async { await Container.shared.alert() } }
  private var cacheFileStore: CacheFileStore { Container.shared.cacheFileStore() }
  private var cachePurger: CachePurger { Container.shared.cachePurger() }
  private var fileManager: any FileManaging { Container.shared.fileManager() }
  private var taskPriority: @Sendable (TaskPriority?) -> TaskPriority? {
    Container.shared.taskPriority()
  }

  private static let log = Log.as(LogSubsystem.Cache.manager)

  static let strandedDownloadAge: Duration = .hours(24)

  // MARK: - State Management

  private let startOnce = Once()
  private let observing = AsyncLatch<Void>()
  private let queueChangeLock = ThreadLock()
  private let currentQueuedEpisodeIDs = ThreadSafe<Set<Episode.ID>>([])
  private let downloadRegistry = ThreadSafe(DownloadRegistry())
  private let downloadLatches = ThreadSafe<[CacheDownloadAttempt: AsyncLatch<Void>]>([:])
  private let downloadStateLock = ThreadLock()

  // MARK: - Initialization

  fileprivate init() {}

  func start() {
    startOnce.run {
      Self.log.debug("start: executing")

      do {
        try fileManager.createDirectory(
          at: Self.cacheDirectory,
          withIntermediateDirectories: true
        )
      } catch {
        Assert.fatal("Couldn't create cache directory?")
      }

      // Reconcile before observing: observers would skip a stale "downloading"
      // row as already-caching, then reconcile clears it, leaving it uncached.
      Task(priority: taskPriority(.utility)) {
        await reconcileStaleDownloads()
        startCurrentEpisodeIDObservation()
        startQueueObservation()
        observing.open()
        removeStrandedDownloads()
        excludeCacheFromBackup()
      }
    }
  }

  // A finished download waits in its staging directory only until finalization, which a
  // suspension or exit can cut short.
  private func removeStrandedDownloads() {
    let fileURLs: [URL]
    do {
      fileURLs = try fileManager.contentsOfDirectory(at: Self.finishedDownloadsDirectory)
    } catch {
      guard !ErrorKit.isMissingFile(error) else { return }
      Self.log.caughtError("removeStrandedDownloads: failed to list staged downloads", error)
      return
    }

    let cutoff = dateProvider.now.addingTimeInterval(-Self.strandedDownloadAge.asTimeInterval)
    var removedCount = 0
    for fileURL in fileURLs {
      do {
        guard try fileManager.addedToDirectoryDate(for: fileURL) < cutoff else { continue }
        try fileManager.removeItem(at: fileURL)
      } catch {
        if !ErrorKit.isMissingFile(error) {
          Self.log.caughtError(
            "removeStrandedDownloads: failed to remove \(fileURL.lastPathComponent)",
            error
          )
        }
        continue
      }
      removedCount += 1
    }

    guard removedCount > 0 else { return }
    Self.log.info("Removed \(removedCount) stranded downloads")
  }

  // Exclude the directory last: its flag marks the pass done, so a pass cut
  // short repeats on the next launch.
  private func excludeCacheFromBackup() {
    do {
      guard try !fileManager.isExcludedFromBackup(Self.cacheDirectory) else { return }

      let cachedFileURLs = try fileManager.contentsOfDirectory(at: Self.cacheDirectory)
      for fileURL in cachedFileURLs {
        excludeFromBackup(fileURL)
      }
      try fileManager.excludeFromBackup(Self.cacheDirectory)
      Self.log.info(
        "excludeCacheFromBackup: excluded cache directory, existing files: \(cachedFileURLs.count)"
      )
    } catch {
      Self.log.caughtError("excludeCacheFromBackup failed", error)
    }
  }

  private func excludeFromBackup(_ url: URL) {
    do {
      try fileManager.excludeFromBackup(url)
    } catch {
      Self.log.caughtError("excludeFromBackup: failed for \(url)", error)
    }
  }

  // Until this returns, a download that an earlier launch claimed but never started still looks
  // like it is running.
  func startAndReconcile() async throws {
    start()
    try await observing.wait()
  }

  // A background launch can suspend once its work finishes, before the queue
  // observation sees that work's queue changes. Runs even if the caller is
  // cancelled, since queue handling records IDs before their downloads start.
  func handOffQueuedDownloads() async {
    await Task {
      let queuedEpisodeIDs: [Episode.ID]
      do {
        try await startAndReconcile()
        queuedEpisodeIDs = try await repo.queuedEpisodeIDs()
      } catch {
        Self.log.caughtError("handOffQueuedDownloads failed", error)
        return
      }
      await handleQueueChange(Set(queuedEpisodeIDs))
    }
    .value
  }

  // Clear downloading flags stranded by a force-quit, which cancels background
  // tasks without delivering their callbacks: any downloading row absent from
  // both the recreated session and terminal-work registry is dead. The
  // lock keeps out a starting download, absent from both until it registers.
  private func reconcileStaleDownloads() async {
    do {
      try await downloadStateLock.waitForClaim()
      defer { downloadStateLock.release() }

      let downloadingIDs = try await repo.downloadingEpisodeIDs()
      guard !downloadingIDs.isEmpty else { return }

      let liveDescriptions = Set(
        await cacheManagerSession.allCreatedTasks.compactMap(\.taskDescription)
      )
      let finalizingEpisodeIDs = Set(downloadRegistry().activeAttempts.keys)
      for episodeID in downloadingIDs
      where !liveDescriptions.contains(String(episodeID.rawValue))
        && !finalizingEpisodeIDs.contains(episodeID)
      {
        Self.log.debug("reconcileStaleDownloads: clearing stranded download for \(episodeID)")
        try await repo.updateDownloading(episodeID, downloading: false)
      }
    } catch {
      Self.log.caughtError("reconcileStaleDownloads failed", error)
    }
  }

  // MARK: - Public Methods

  @discardableResult
  func downloadToCache(for episodeID: Episode.ID) async throws -> URLSessionDownloadTask.ID? {
    Self.log.trace("downloadToCache: \(episodeID)")

    let podcastEpisode = try await repo.podcastEpisode(episodeID)
    guard let podcastEpisode else {
      Self.log.warning("Episode \(episodeID) not found for cache operation")
      return nil
    }

    guard let attempt = try await startDownload(for: podcastEpisode) else { return nil }
    return attempt.taskID
  }

  func cachedURL(downloadingIfNeeded episodeID: Episode.ID) async throws -> CachedURL? {
    guard let podcastEpisode = try await repo.podcastEpisode(episodeID) else {
      Self.log.warning("Episode \(episodeID) not found for cache operation")
      return nil
    }

    let attempt: CacheDownloadAttempt
    switch podcastEpisode.episode.cacheStatus {
    case .cached:
      if let cachedURL = podcastEpisode.episode.cachedURL,
        fileManager.fileExists(at: cachedURL.rawValue)
      {
        return cachedURL
      }
      // The row says cached but the file is gone (e.g. an interrupted
      // clearCache): clear the stale filename and download fresh.
      Self.log.warning("cachedURL: cached file missing on disk for \(episodeID), re-downloading")
      try await repo.updateCachedFilename(episodeID, cachedFilename: nil)
      guard let startedAttempt = try await startOrJoinDownload(for: podcastEpisode) else {
        return try await repo.episode(episodeID)?.cachedURL
      }
      attempt = startedAttempt
    case .uncached:
      guard let startedAttempt = try await startOrJoinDownload(for: podcastEpisode) else {
        return try await repo.episode(episodeID)?.cachedURL
      }
      attempt = startedAttempt
    case .caching:
      if let activeAttempt = try await activeAttemptOrClearStranded(for: episodeID) {
        attempt = activeAttempt
      } else {
        guard let restartedAttempt = try await startOrJoinDownload(for: podcastEpisode) else {
          return try await repo.episode(episodeID)?.cachedURL
        }
        attempt = restartedAttempt
      }
    }

    // Register before re-reading state so a completion after this point opens
    // the latch rather than signaling an empty slot.
    let latch = downloadLatches { latches -> AsyncLatch<Void> in
      if let existing = latches[attempt] { return existing }
      let fresh = AsyncLatch<Void>()
      latches[attempt] = fresh
      return fresh
    }

    // Re-read after registering: downloading is cleared before the signal, so
    // still-downloading means the signal is still coming.
    guard let current = try await repo.episode(episodeID) else {
      signalDownloadComplete(for: attempt)
      return nil
    }
    if let cachedURL = current.cachedURL {
      signalDownloadComplete(for: attempt)
      return cachedURL
    }
    if current.downloading, downloadRegistry().activeAttempts[episodeID] == attempt {
      try await latch.wait()
    } else {
      signalDownloadComplete(for: attempt)
    }
    // Read once more, since the download may have finished after the last read.
    return try await repo.episode(episodeID)?.cachedURL
  }

  func signalDownloadComplete(for attempt: CacheDownloadAttempt) {
    downloadRegistry { registry in
      if let current = registry.activeAttempts[attempt.episodeID] {
        guard current == attempt else { return }
      }
      registry.activeAttempts.removeValue(forKey: attempt.episodeID)
      sharedState.clearDownloadProgress(for: attempt.episodeID)
    }
    downloadLatches { $0.removeValue(forKey: attempt) }?.open()
  }

  func updateDownloadProgress(_ progress: Double, for attempt: CacheDownloadAttempt) {
    downloadRegistry { registry in
      guard registry.activeAttempts[attempt.episodeID] == attempt else { return }
      sharedState.updateDownloadProgress(for: attempt.episodeID, progress: progress)
    }
  }

  @discardableResult
  func clearDownloadIfCurrent(_ attempt: CacheDownloadAttempt) async throws -> Bool {
    try await downloadStateLock.waitForClaim()
    defer { downloadStateLock.release() }

    guard isCurrentDownloadAttempt(attempt) else { return false }
    return try await repo.updateDownloading(attempt.episodeID, downloading: false)
  }

  func storeDownloadedFileIfCurrent(
    at sourceURL: URL,
    for attempt: CacheDownloadAttempt,
    cachedFilename: String,
    duration: CMTime?
  ) async throws -> CacheFileStorage? {
    try await downloadStateLock.waitForClaim()
    defer { downloadStateLock.release() }

    guard isCurrentDownloadAttempt(attempt) else { return nil }

    let storage = try await cacheFileStore.storeDownloadedFile(
      at: sourceURL,
      for: attempt.episodeID,
      cachedFilename: cachedFilename,
      duration: duration
    )
    if case .installed(let cachedURL) = storage {
      excludeFromBackup(cachedURL.rawValue)
      await cachePurger.schedulePurge()
    }
    return storage
  }

  func claimDownloadCompletion(for attempt: CacheDownloadAttempt) -> Bool {
    downloadRegistry { registry in
      guard !registry.invalidatedEpisodeIDs.contains(attempt.episodeID) else {
        return false
      }
      if let activeAttempt = registry.activeAttempts[attempt.episodeID] {
        return activeAttempt == attempt
      }
      registry.activeAttempts[attempt.episodeID] = attempt
      return true
    }
  }

  func isDownloadActive(_ attempt: CacheDownloadAttempt) -> Bool {
    let registry = downloadRegistry()
    return !registry.invalidatedEpisodeIDs.contains(attempt.episodeID)
      && registry.activeAttempts[attempt.episodeID] == attempt
  }

  func isDownloadInvalidated(_ attempt: CacheDownloadAttempt) -> Bool {
    downloadRegistry().invalidatedEpisodeIDs.contains(attempt.episodeID)
  }

  func cancelDownloads(for episodeIDs: Set<Episode.ID>) async {
    guard !episodeIDs.isEmpty else { return }

    downloadRegistry { registry in
      registry.invalidatedEpisodeIDs.formUnion(episodeIDs)
      for episodeID in episodeIDs {
        registry.activeAttempts.removeValue(forKey: episodeID)
      }
    }
    let latches = downloadLatches { latches in
      let attempts = latches.keys.filter { episodeIDs.contains($0.episodeID) }
      var removed: [AsyncLatch<Void>] = []
      for attempt in attempts {
        if let latch = latches.removeValue(forKey: attempt) {
          removed.append(latch)
        }
      }
      return removed
    }
    for episodeID in episodeIDs {
      sharedState.clearDownloadProgress(for: episodeID)
    }
    for latch in latches {
      latch.open()
    }

    let descriptions = Set(episodeIDs.map { String($0.rawValue) })
    let tasks = await cacheManagerSession.allCreatedTasks.filter {
      guard let taskDescription = $0.taskDescription else { return false }
      return descriptions.contains(taskDescription)
    }
    for task in tasks {
      task.cancel()
    }
    Self.log.debug(
      "Invalidated \(episodeIDs.count) deleted episode downloads and cancelled \(tasks.count) live tasks"
    )
  }

  @discardableResult
  func clearCache(for episodeID: Episode.ID) async throws -> CacheFileDisposition? {
    Self.log.debug("clearCache: \(episodeID)")

    guard var episode = try await repo.episode(episodeID) else {
      Self.log.warning("Episode \(episodeID) not found for cache operation")
      return nil
    }

    guard await Self.canClearCache(episode)
    else {
      Self.log.debug("Can't clear cache for: \(episode.toString)")
      return nil
    }

    if episode.downloading {
      try await stopDownload(for: episodeID)
      guard let refreshedEpisode = try await repo.episode(episodeID) else {
        Self.log.warning("Episode \(episodeID) disappeared while stopping its download")
        return nil
      }
      episode = refreshedEpisode
    }

    guard let cachedURL = episode.cachedURL else {
      Self.log.debug("episode: \(episode.toString) has no cached file")
      return nil
    }

    let disposition: CacheFileDisposition?
    do {
      disposition = try await cacheFileStore.releaseReference(
        for: episode.id,
        cachedFilename: cachedURL.lastPathComponent
      )
    } catch {
      Self.log.caughtError(
        "clearCache: failed to release cached file for \(episode.toString)",
        error
      )
      throw error
    }

    guard let disposition else {
      Self.log.debug("clearCache: cache reference changed for \(episode.toString)")
      return nil
    }

    switch disposition {
    case .retained:
      Self.log.debug("cache reference released; shared file retained for: \(episode.toString)")
    case .removed:
      Self.log.debug("cache cleared for: \(episode.toString)")
    case .alreadyMissing:
      Self.log.debug("clearCache: cached file already missing for \(episode.toString)")
    }

    return disposition
  }

  // MARK: - Private Helpers

  // An absent entry means no replacement has superseded this attempt.
  private func isCurrentDownloadAttempt(_ attempt: CacheDownloadAttempt) -> Bool {
    downloadRegistry { registry in
      guard !registry.invalidatedEpisodeIDs.contains(attempt.episodeID) else {
        return false
      }
      guard let current = registry.activeAttempts[attempt.episodeID] else { return true }
      return current == attempt
    }
  }

  private func startDownload(for podcastEpisode: PodcastEpisode) async throws
    -> CacheDownloadAttempt?
  {
    try await downloadStateLock.waitForClaim()
    defer { downloadStateLock.release() }

    guard try await repo.claimForDownloadIfUncached(podcastEpisode.id) else {
      Self.log.trace("startDownload: episode \(podcastEpisode.id) was not uncached")
      return nil
    }

    var request = URLRequest(url: podcastEpisode.episode.mediaURL.rawValue)
    request.allowsExpensiveNetworkAccess = true
    request.allowsConstrainedNetworkAccess = true

    // taskDescription is the stable per-episode identifier the delegate uses
    // to map a finished download back to its episode. Setting it BEFORE
    // resume() guarantees it's there when the system invokes any callback,
    // including across an app relaunch that reattaches to this background
    // session.
    let downloadTask = cacheManagerSession.createDownloadTask(
      with: request,
      taskDescription: String(podcastEpisode.id.rawValue)
    )
    let attempt = CacheDownloadAttempt(
      episodeID: podcastEpisode.id,
      taskID: downloadTask.taskID
    )
    let registered = downloadRegistry { registry in
      guard !registry.invalidatedEpisodeIDs.contains(podcastEpisode.id) else {
        return false
      }
      registry.activeAttempts[podcastEpisode.id] = attempt
      return true
    }
    guard registered else {
      downloadTask.cancel()
      return nil
    }
    sharedState.clearDownloadProgress(for: podcastEpisode.id)
    downloadTask.resume()
    return attempt
  }

  private func stopDownload(for episodeID: Episode.ID) async throws {
    try await downloadStateLock.waitForClaim()
    defer { downloadStateLock.release() }

    if let activeAttempt = await activeDownloadAttempt(for: episodeID) {
      let liveTask = await cacheManagerSession.allCreatedTasks.first {
        $0.taskID == activeAttempt.taskID
      }
      liveTask?.cancel()
    }
    sharedState.clearDownloadProgress(for: episodeID)
    try await repo.updateDownloading(episodeID, downloading: false)
  }

  private func startOrJoinDownload(for podcastEpisode: PodcastEpisode) async throws
    -> CacheDownloadAttempt?
  {
    if let attempt = try await startDownload(for: podcastEpisode) { return attempt }
    return await activeDownloadAttempt(for: podcastEpisode.id)
  }

  // A starting download holds the lock from claiming its row until it registers its
  // attempt, so only under the lock does a missing attempt mean a stranded download.
  private func activeAttemptOrClearStranded(for episodeID: Episode.ID) async throws
    -> CacheDownloadAttempt?
  {
    try await downloadStateLock.waitForClaim()
    defer { downloadStateLock.release() }

    if let activeAttempt = await activeDownloadAttempt(for: episodeID) { return activeAttempt }
    Self.log.debug("cachedURL: clearing stranded download for \(episodeID)")
    try await repo.updateDownloading(episodeID, downloading: false)
    return nil
  }

  private func activeDownloadAttempt(for episodeID: Episode.ID) async -> CacheDownloadAttempt? {
    if let activeAttempt = downloadRegistry().activeAttempts[episodeID] {
      return activeAttempt
    }

    let description = String(episodeID.rawValue)
    let task = await cacheManagerSession.allCreatedTasks.first {
      $0.taskDescription == description
    }

    // Check again even without a task: a background session drops one that
    // finishes meanwhile, but only after the delegate has claimed its completion.
    return downloadRegistry { registry in
      guard !registry.invalidatedEpisodeIDs.contains(episodeID) else { return nil }
      if let activeAttempt = registry.activeAttempts[episodeID] {
        return activeAttempt
      }
      guard let task else { return nil }
      let reattachedAttempt = CacheDownloadAttempt(episodeID: episodeID, taskID: task.taskID)
      registry.activeAttempts[episodeID] = reattachedAttempt
      return reattachedAttempt
    }
  }

  private func startCurrentEpisodeIDObservation() {
    Self.log.debug("startCurrentEpisodeIDObservation: starting")

    longLivedTasks.run(priority: taskPriority(.utility)) {
      for await episodeID in sharedState.$currentEpisodeID.stream() {
        guard let episodeID else { continue }
        Self.log.debug("handleCurrentEpisodeIDChange: new episode: \(episodeID)")
        do {
          try await downloadToCache(for: episodeID)
        } catch {
          Self.log.caughtError(
            "handleCurrentEpisodeIDChange: failed to cache episode \(episodeID)",
            error
          )
        }
      }
    }
  }

  private func startQueueObservation() {
    Self.log.debug("startQueueObservation: starting")

    longLivedTasks.run(priority: taskPriority(.utility)) {
      for await episodes in sharedState.$queuedPodcastEpisodes.stream() {
        let queuedEpisodeIDs = Set(episodes.map(\.id))
        await handleQueueChange(queuedEpisodeIDs)
      }
    }
  }

  private func handleQueueChange(_ queuedEpisodeIDs: Set<Episode.ID>) async {
    do {
      try await queueChangeLock.waitForClaim()
    } catch {
      Self.log.caughtError("handleQueueChange: stopped waiting for queue handling", error)
      return
    }
    defer { queueChangeLock.release() }

    let newEpisodeIDs = queuedEpisodeIDs.subtracting(currentQueuedEpisodeIDs())
    currentQueuedEpisodeIDs(queuedEpisodeIDs)

    Self.log.debug(
      """
      handleQueueChange:
        new queue IDs: 
          \(newEpisodeIDs)
      """
    )

    await withDiscardingTaskGroup { group in
      for episodeID in newEpisodeIDs {
        group.addTask { [episodeID] in
          do {
            try await downloadToCache(for: episodeID)
          } catch {
            Self.log.caughtError(
              "handleQueueChange: failed to cache episode \(episodeID)",
              error
            )
          }
        }
      }
    }
  }

  // MARK: - Static Helpers

  @MainActor
  static func canClearCache(_ episode: any EpisodeFoundational) -> Bool {
    guard !episode.queued else { return false }
    if let episodeID = episode.episodeID,
      Container.shared.transcriptionQueue().progress[episodeID] != nil
    {
      return false
    }
    guard let currentEpisodeID = Container.shared.sharedState().$currentEpisodeID.value else {
      return true
    }
    return currentEpisodeID != episode.episodeID
  }

  static func resolveCachedFilepath(for fileName: String) -> CachedURL {
    Assert.precondition(!fileName.isEmpty, "Empty fileName in resolveCachedFilepath?")

    return CachedURL(cacheDirectory.appendingPathComponent(fileName))
  }

  static var cacheDirectory: URL {
    AppInfo.applicationSupportDirectory.appendingPathComponent("episodes")
  }

  static var finishedDownloadsDirectory: URL {
    Container.shared.fileManager().temporaryDirectory.appendingPathComponent("finished-downloads")
  }
}
