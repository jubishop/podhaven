// Copyright Justin Bishop, 2025

public import FactoryKit
import Foundation
public import GRDB
import Logging
import PodHavenKit
import Tagged

extension Container {
  public var refreshManager: Factory<RefreshManager> {
    Factory(self) { RefreshManager() }.scope(.cached)
  }
}

public struct RefreshManager: Sendable {
  public enum Trigger: Sendable {
    case scheduled
    case user
  }

  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.connectionState) private var connectionState
  @DynamicInjected(\.dateProvider) private var dateProvider
  @DynamicInjected(\.embeddingProcessor) private var embeddingProcessor
  @DynamicInjected(\.newEpisodeAutomationStore) private var newEpisodeAutomationStore
  @DynamicInjected(\.publisherTranscriptProcessor) private var publisherTranscriptProcessor
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.transcriptionProcessor) private var transcriptionProcessor
  @DynamicInjected(\.userNotificationManager) private var userNotificationManager

  private static let log = Log.as(LogSubsystem.Feed.refreshManager)

  // A scheduled refresh skips a failing feed for initialBackoff, doubling with
  // each consecutive failure up to maximumBackoff.
  private static let initialBackoff: Duration = .hours(1)
  private static let maximumBackoff: Duration = .hours(24)
  // Cancellation and lost connectivity say nothing about the feed.
  private static let nonFeedURLErrorCodes: Set<URLError.Code> = [
    .cancelled,
    .notConnectedToInternet,
    .networkConnectionLost,
    .dataNotAllowed,
    .internationalRoamingOff,
    .callIsActive,
  ]

  private let downloadManager: DownloadManager
  private let inFlight = ThreadSafe<Set<URL>>([])
  // Feeds that are too large or fail to parse stay stale and keep retrying, so
  // warn once per process.
  private let reportedUndecodableFeeds = ThreadSafe<Set<URL>>([])
  // A feed whose new URL another podcast holds tries to move on every refresh,
  // so warn once per process.
  private let reportedFeedURLCollisions = ThreadSafe<Set<URL>>([])
  private let interruptedAutomations = ThreadSafe<[NewEpisodeAutomation]>([])
  private let readInterruptedAutomationsOnce = AsyncOnce()
  private let finishInterruptedAutomationsOnce = AsyncOnce()

  // MARK: - Initialization

  fileprivate init() {
    downloadManager = DownloadManager(
      session: Container.shared.podcastFeedSession(),
      byteLimit: PodcastFeed.downloadByteLimit,
      maxConcurrentDownloads: 8
    )
  }

  // MARK: - Refresh Management

  public func performRefresh(
    trigger: Trigger,
    stalenessThreshold: Duration,
    filter: SQLExpression = AppDB.noOp,
    limit: Int = Int.max
  ) async throws {
    Self.log.debug(
      """
      performRefresh:
        stalenessThreshold: \(stalenessThreshold)
      """
    )

    let now = dateProvider.now
    let backoffFilter: SQLExpression
    switch trigger {
    case .scheduled:
      backoffFilter =
        Podcast.Columns.refreshBackoffUntil == nil || Podcast.Columns.refreshBackoffUntil <= now
    case .user:
      backoffFilter = AppDB.noOp
    }
    let stalePodcasts = try await repo.allPodcasts(
      Podcast.Columns.lastUpdate < now.advanced(by: -stalenessThreshold.asTimeInterval)
        && backoffFilter
        && filter,
      // Failing feeds go last so they can't take a healthy feed's slot.
      order: [Podcast.Columns.refreshFailureCount.asc, Podcast.Columns.lastUpdate.asc],
      limit: limit
    )
    Self.log.debug(
      "performRefresh: fetched \(stalePodcasts.count) stale podcasts (limit: \(limit))"
    )

    let collected = await withTaskGroup(
      of: PendingFlush?.self,
      returning: [PendingFlush].self
    ) { group in
      for podcast in stalePodcasts {
        group.addTask { [podcast] in
          let outcome: RefreshOutcome
          do {
            outcome = try await performRefreshCycle(podcast: podcast)
          } catch {
            Self.log.caughtError(
              "Failed to refresh podcast: \(podcast.toString)",
              error,
              level: .info
            )
            return nil
          }
          guard case .pending(let pending) = outcome else { return nil }
          return pending
        }
      }
      var results = [PendingFlush](capacity: stalePodcasts.count)
      for await result in group {
        if let result {
          results.append(result)
        }
      }
      return results
    }

    // Behind a captive portal or in a DNS outage the path reads satisfied but
    // every fetch fails. When several feeds all fail that way, one of them
    // having refreshed within maximumBackoff without failing since, blame the
    // network and record nothing.
    let networkFailed =
      collected.count > 1
      && collected.allSatisfy {
        if case .failed(_, _, .feedOrNetwork, _) = $0.result { true } else { false }
      }
      && stalePodcasts.contains { podcast in
        podcast.refreshFailureCount == 0
          && podcast.lastUpdate >= now.advanced(by: -Self.maximumBackoff.asTimeInterval)
          && collected.contains { $0.id == podcast.id }
      }
    if networkFailed {
      Self.log.notice(
        "performRefresh: all \(collected.count) feeds failed as without working internet; recording no failures"
      )
    }

    if !collected.isEmpty {
      let urls = collected.map(\.url)
      // Task to execute even inside cancellation: ensures the results
      // collected for series that already finished refreshing get flushed
      // before performRefresh returns, so the next cycle sees them as fresh
      // or backed off. inFlight URLs stay claimed until the flush commits (or
      // fails) so a racing refresh cannot re-fetch a series whose result
      // hasn't yet hit the DB.
      await Task {
        defer { inFlight { state in for url in urls { state.remove(url) } } }
        do {
          try await flush(networkFailed ? [] : collected)
        } catch {
          Self.log.caughtError(
            "performRefresh: failed to flush \(collected.count) refresh results",
            error
          )
        }
      }
      .value
    }

    await publisherTranscriptProcessor.makeForegroundProgress()
    Self.log.debug("performRefresh: completed")
  }

  public func refreshSeries(podcast: Podcast) async throws {
    Self.log.trace(
      """
      refreshSeries:
        podcast: \(podcast.toString)
      """
    )

    switch try await performRefreshCycle(podcast: podcast) {
    case .skipped:
      break
    case .unrecorded(let error):
      throw error
    case .pending(let pending):
      defer { inFlight { $0.remove(pending.url) } }
      // Record the refresh even if the caller is cancelled after the feed write.
      try await Task { try await flush([pending]) }.value
      if case .failed(_, _, _, let error) = pending.result { throw error }
    }
    await publisherTranscriptProcessor.makeForegroundProgress()
  }

  // MARK: - Interrupted Automation

  // Finishes, once per launch, what an earlier launch's new episodes still need because the app
  // ended before it was done.
  package func finishInterruptedAutomations() async {
    await finishInterruptedAutomationsOnce.run {
      await readInterruptedAutomations()
      let automations = interruptedAutomations()
      interruptedAutomations([])
      guard !automations.isEmpty else { return }

      Self.log.info(
        """
        finishInterruptedAutomations: finishing \(automations.map(\.jobs.count).reduce(0, +)) \
        jobs for new episodes of \(automations.count) podcasts
        """
      )
      do {
        try await cacheManager.startAndReconcile()
      } catch {
        Self.log.caughtError("finishInterruptedAutomations: cache manager never started", error)
        return
      }
      await withDiscardingTaskGroup { group in
        for automation in automations {
          group.addTask { await automate(automation) }
        }
      }
    }
  }

  // Must finish before this launch first saves new episodes, whose jobs are its own to finish.
  private func readInterruptedAutomations() async {
    await readInterruptedAutomationsOnce.run {
      do {
        interruptedAutomations(try await newEpisodeAutomationStore.unfinished())
      } catch {
        Self.log.caughtError("readInterruptedAutomations: failed", error)
      }
    }
  }

  // MARK: - Private Helpers

  private enum RefreshOutcome {
    // Another refresh holds the feed, or its podcast was deleted mid-refresh.
    case skipped
    // Cancellation or lost connectivity, which records no failure.
    case unrecorded(any Error)
    // The caller removes the URL from inFlight once this flush commits, so a
    // racing refresh of the still-stale row can't slip through the gap.
    case pending(PendingFlush)
  }

  private enum RefreshResult {
    case refreshed(lastUpdate: Date, feedValidators: HTTPValidators?)
    case failed(failureCount: Int, backoffUntil: Date, cause: FailureCause, error: any Error)
  }

  private enum FailureCause {
    // The feed's server answered with an error status, or the feed arrived
    // but couldn't be applied, so the network worked.
    case feed
    // The fetch failed, or brought back something other than a feed, as it
    // would on a network without working internet.
    case feedOrNetwork
  }

  private typealias PendingFlush = (id: Podcast.ID, url: URL, result: RefreshResult)

  private func flush(_ pendingFlushes: [PendingFlush]) async throws {
    var refreshes: [(id: Podcast.ID, lastUpdate: Date, feedValidators: HTTPValidators?)] = []
    var failures: [(id: Podcast.ID, failureCount: Int, backoffUntil: Date)] = []
    for pending in pendingFlushes {
      switch pending.result {
      case .refreshed(let lastUpdate, let feedValidators):
        refreshes.append((pending.id, lastUpdate, feedValidators))
      case .failed(let failureCount, let backoffUntil, _, _):
        failures.append((pending.id, failureCount, backoffUntil))
      }
    }
    if !refreshes.isEmpty {
      try await repo.updateLastUpdates(refreshes)
    }
    if !failures.isEmpty {
      try await repo.recordRefreshFailures(failures)
    }
  }

  private func failure(
    of podcast: Podcast,
    cause: FailureCause,
    error: any Error
  ) -> PendingFlush {
    let failureCount = podcast.refreshFailureCount + 1
    var backoff = Self.initialBackoff
    var doublings = failureCount - 1
    while doublings > 0, backoff < Self.maximumBackoff {
      backoff *= 2
      doublings -= 1
    }
    let backoffUntil = dateProvider.now.advanced(
      by: min(backoff, Self.maximumBackoff).asTimeInterval
    )
    Self.log.debug(
      "failure: \(podcast.toString) failed \(failureCount) times in a row, backing off until \(backoffUntil)"
    )
    return PendingFlush(
      id: podcast.id,
      url: podcast.feedURL.rawValue,
      result: .failed(
        failureCount: failureCount,
        backoffUntil: backoffUntil,
        cause: cause,
        error: error
      )
    )
  }

  private func performRefreshCycle(
    podcast: Podcast
  ) async throws -> RefreshOutcome {
    let url = podcast.feedURL.rawValue

    let alreadyInFlight = inFlight { !$0.insert(url).inserted }
    if alreadyInFlight {
      Self.log.debug(
        "performRefreshCycle: \(podcast.toString) already in-flight; skipping"
      )
      return .skipped
    }

    var releaseOnExit = true
    defer { if releaseOnExit { inFlight { $0.remove(url) } } }

    let feedValidators = podcast.feedValidators
    let downloadTask = await downloadManager.addURL(url, validators: feedValidators)
    let downloadData: DownloadData
    let podcastFeed: PodcastFeed
    do {
      downloadData = try await downloadTask.downloadFinished()
      podcastFeed = try await PodcastFeed.parse(downloadData)
    } catch let error as HTTPStatusError where error.statusCode == 304 && feedValidators != nil {
      Self.log.trace("performRefreshCycle: \(podcast.toString) not modified")
      releaseOnExit = false
      return .pending(
        PendingFlush(
          id: podcast.id,
          url: url,
          result: .refreshed(lastUpdate: dateProvider.now, feedValidators: feedValidators)
        )
      )
    } catch {
      let level: Logger.Level
      switch error {
      case is DecodingError, is ResponseTooLargeError, PodcastFeedError.notXML:
        level = reportedUndecodableFeeds { $0.insert(url).inserted } ? .warning : .notice
      default:
        level = .notice
      }
      Self.log.caughtError(
        """
        Failed to parse podcast feed
          Podcast: \(podcast.toString)
          FeedURL: \(podcast.feedURL)
        """,
        error,
        level: level
      )
      if Task.isCancelled || error is CancellationError {
        return .unrecorded(CancellationError())
      }
      if let urlError = error as? URLError {
        if Self.nonFeedURLErrorCodes.contains(urlError.code) { return .unrecorded(error) }
        // An offline fetch waits for connectivity and then times out, so report
        // it as offline.
        let path = try await connectionState.currentPath()
        if !path.isSatisfied {
          return .unrecorded(
            URLError(.notConnectedToInternet, userInfo: [NSUnderlyingErrorKey: urlError])
          )
        }
      }
      releaseOnExit = false
      return .pending(
        failure(
          of: podcast,
          cause: error is HTTPStatusError ? .feed : .feedOrNetwork,
          error: error
        )
      )
    }

    let existingEpisodes = try await repo.feedMergeEpisodes(
      podcastID: podcast.id,
      matching: podcastFeed.episodeMediaGUIDs
    )

    var feedURL = podcastFeed.updatedFeedURL
    if feedURL != podcast.feedURL,
      !(try await repo.allPodcasts(Podcast.Columns.feedURL == feedURL).isEmpty)
    {
      if reportedFeedURLCollisions({ $0.insert(url).inserted }) {
        Self.log.warning(
          """
          Feed moved to a URL another podcast holds, keeping its current URL
            Podcast: \(podcast.toString)
            MovedTo: \(feedURL)
          """
        )
      }
      feedURL = podcast.feedURL
    }

    let appliedAt: Date?
    do {
      appliedAt = try await applyParsedFeed(
        podcast: podcast,
        podcastFeed: podcastFeed,
        feedURL: feedURL,
        existingEpisodes: existingEpisodes
      )
    } catch {
      if Task.isCancelled { return .unrecorded(CancellationError()) }
      releaseOnExit = false
      return .pending(failure(of: podcast, cause: .feed, error: error))
    }
    guard let lastUpdate = appliedAt else { return .skipped }
    releaseOnExit = false
    return .pending(
      PendingFlush(
        id: podcast.id,
        url: url,
        result: .refreshed(
          lastUpdate: lastUpdate,
          // Validators from the old URL don't describe the feed at its new one.
          feedValidators: feedURL == podcast.feedURL ? downloadData.validators : nil
        )
      )
    )
  }

  // Returns nil when the podcast was deleted mid-refresh.
  private func applyParsedFeed(
    podcast: Podcast,
    podcastFeed: PodcastFeed,
    feedURL: FeedURL,
    existingEpisodes: [FeedMergeEpisode]
  ) async throws -> Date? {
    Self.log.trace(
      """
      applyParsedFeed
        podcast: \(podcast.toString)
        podcastFeed: \(podcastFeed.toString)
      """
    )

    let newUnsavedPodcast: UnsavedPodcast
    do {
      newUnsavedPodcast = try podcastFeed.toUnsavedPodcast(merging: podcast, feedURL: feedURL)
    } catch {
      Self.log.caughtError(
        """
        Failed to convert PodcastFeed to UnsavedPodcast
          Podcast: \(podcast.toString)
          PodcastFeed: \(podcastFeed.toString)
        """,
        error
      )
      throw error
    }
    let newPodcast = Podcast(
      id: podcast.id,
      creationDate: podcast.creationDate,
      from: newUnsavedPodcast
    )
    var unsavedEpisodes: [UnsavedEpisode] = []
    var updatedEpisodes: [FeedMergeEpisode] = []
    var embeddingWorkCreated = false

    let episodeMatches = podcastFeed.toEpisodeMatches(merging: existingEpisodes)
    var matchedEpisodeIDs = Set<Episode.ID>(capacity: episodeMatches.count)
    for episodeMatch in episodeMatches {
      let unsavedEpisode = episodeMatch.unsavedEpisode
      if let existingEpisode = episodeMatch.storedEpisode {
        matchedEpisodeIDs.insert(existingEpisode.id)
        let updatedEpisode = FeedMergeEpisode(
          id: existingEpisode.id,
          from: unsavedEpisode
        )

        if !existingEpisode.rssEquals(updatedEpisode) {
          if existingEpisode.title != updatedEpisode.title
            || existingEpisode.description != updatedEpisode.description
          {
            embeddingWorkCreated = true
          }
          updatedEpisodes.append(updatedEpisode)
        }
      } else {
        embeddingWorkCreated = true
        unsavedEpisodes.append(unsavedEpisode)
      }
    }

    // A stored episode that left the feed gives up a GUID an item now holds,
    // taking the one an item without a GUID gets, so its row and user state stay.
    let feedGUIDs = Set(episodeMatches.map(\.unsavedEpisode.guid))
    for existingEpisode in existingEpisodes
    where !matchedEpisodeIDs.contains(existingEpisode.id)
      && feedGUIDs.contains(existingEpisode.guid)
    {
      var departedEpisode = existingEpisode
      departedEpisode.guid = GUID(existingEpisode.mediaURL.absoluteString)
      updatedEpisodes.append(departedEpisode)
    }

    Self.log.log(
      level: unsavedEpisodes.isEmpty ? .trace : .debug,
      """
      applyParsedFeed: \(podcast.toString)
        \(unsavedEpisodes.count) new episodes
        \(updatedEpisodes.count) updated episodes
        New Episodes are:
        \(unsavedEpisodes.map { "    \($0.toString)" }.joined(separator: "\n"))
      """
    )

    let now = dateProvider.now
    let podcastToUpdate = podcast.rssEquals(newPodcast) ? nil : newPodcast
    if let podcastToUpdate,
      podcast.title != podcastToUpdate.title
        || podcast.description != podcastToUpdate.description
    {
      embeddingWorkCreated = true
    }
    let hasChanges =
      podcastToUpdate != nil || !unsavedEpisodes.isEmpty || !updatedEpisodes.isEmpty

    if !hasChanges {
      return now
    }

    await readInterruptedAutomations()
    let feedUpdate: SeriesFeedUpdate
    do {
      feedUpdate = try await repo.updateSeriesFromFeed(
        podcast: podcast,
        updatedPodcast: podcastToUpdate,
        unsavedEpisodes: unsavedEpisodes,
        existingEpisodes: updatedEpisodes
      )
    } catch {
      var description = podcast.toString
      if !updatedEpisodes.isEmpty {
        description +=
          "\nEpisodes:\n    \(updatedEpisodes.map { "[\($0.id)] - \($0.title)" }.joined(separator: "\n    "))"
      }
      if !unsavedEpisodes.isEmpty {
        description +=
          "\nUnsavedEpisodes:\n    \(unsavedEpisodes.map(\.toString).joined(separator: "\n    "))"
      }
      // A deleted podcast's new episodes have no row to reference.
      let podcastWasDeleted =
        if let databaseError = error as? DatabaseError {
          databaseError.extendedResultCode == .SQLITE_CONSTRAINT_FOREIGNKEY
        } else {
          false
        }
      Self.log.caughtError(
        """
        Failed to update Podcast ID: \(podcast.id.rawValue)
          \(description)
        """,
        error,
        level: podcastWasDeleted ? .debug : .error
      )
      if podcastWasDeleted { return nil }
      throw error
    }

    if feedUpdate.publisherTranscriptWorkCreated {
      publisherTranscriptProcessor.workBecameAvailable()
    }
    if embeddingWorkCreated {
      embeddingProcessor.workBecameAvailable()
    }

    if let newEpisodeAutomation = feedUpdate.automation {
      // Finish after the feed transaction commits, even if the refresh caller is
      // cancelled: later refreshes no longer see these episodes as new.
      await Task { await automate(newEpisodeAutomation) }.value
    }

    return now
  }

  private func automate(_ automation: NewEpisodeAutomation) async {
    let podcast = automation.podcast
    for kind in NewEpisodeAutomationJob.Kind.allCases {
      let episodes = automation.episodes(awaiting: kind)
      guard !episodes.isEmpty else { continue }

      var finishedIDs = episodes.map(\.id)
      // The podcast's settings may have changed since an earlier launch saved the job.
      if kind.isRequested(by: podcast) {
        switch kind {
        case .transcription:
          guard await transcribe(finishedIDs, of: podcast) else { continue }
        case .cache:
          finishedIDs = await cache(finishedIDs, save: podcast.cacheAllEpisodes == .save)
        case .notification:
          await userNotificationManager.scheduleNewEpisodeNotification(
            podcast: podcast,
            episodes: episodes
          )
        }
      }

      do {
        try await newEpisodeAutomationStore.remove(kind, of: finishedIDs)
      } catch {
        Self.log.caughtError(
          "automate: failed to clear \(finishedIDs.count) finished \(kind) jobs",
          error
        )
      }
    }
  }

  // Returns false when a later launch should retry.
  private func transcribe(_ episodeIDs: [Episode.ID], of podcast: Podcast) async -> Bool {
    do {
      try await transcriptionProcessor.enqueue(episodeIDs)
    } catch let error as TranscriptionQueueError {
      Self.log.caughtError(
        """
        automate: dropped automatic transcription for \
        \(episodeIDs.count) new episodes from podcast \(podcast.id)
        """,
        error,
        level: .notice
      )
    } catch {
      Self.log.caughtError(
        """
        automate: failed to enqueue automatic transcription for \
        \(episodeIDs.count) new episodes from podcast \(podcast.id)
        """,
        error
      )
      return false
    }
    return true
  }

  // Leaves out the episodes a later launch should retry.
  private func cache(_ episodeIDs: [Episode.ID], save: Bool) async -> [Episode.ID] {
    var finishedIDs: [Episode.ID] = []
    for episodeID in episodeIDs {
      if save {
        do {
          try await repo.updateSaveInCache(episodeID, saveInCache: true)
        } catch {
          Self.log.caughtError(
            "automate: failed to set saveInCache for episode \(episodeID)",
            error
          )
          continue
        }
      }
      do {
        try await cacheManager.downloadToCache(for: episodeID)
      } catch {
        Self.log.caughtError("automate: failed to cache episode \(episodeID)", error)
        continue
      }
      finishedIDs.append(episodeID)
    }
    return finishedIDs
  }
}
