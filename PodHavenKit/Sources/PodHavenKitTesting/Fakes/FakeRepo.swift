// Copyright Justin Bishop, 2025

public import CoreMedia
public import FactoryKit
public import Foundation
public import GRDB
public import Logging
public import PodHavenData
public import PodHavenKit
public import Tagged

extension Container {
  public var fakeRepo: Factory<FakeRepo> {
    Factory(self) { FakeRepo(self.makeRepo()) }.scope(.cached)
  }
}

public actor FakeRepo: Databasing, Sendable, FakeCallable {
  public typealias AfterMarkFinished = @Sendable (Episode.ID) async -> Void
  public typealias BeforeBulkPodcastDelete = @Sendable () async throws -> Void

  public let callOrder = ThreadSafe<Int>(0)
  public let callsByType = ThreadSafe<[ObjectIdentifier: [any MethodCalling]]>([:])
  public nonisolated let refreshEpisodeRowsRead = ThreadSafe<Int>(0)
  private var afterMarkFinishedHandler: AfterMarkFinished?
  private var beforeBulkPodcastDeleteHandler: BeforeBulkPodcastDelete?
  private var beforeCurrentTimeUpdate: (@Sendable () async -> Void)?
  private var beforeCachedEpisodesFetch: (@Sendable () async -> Void)?

  // One-shot error to throw from `updateSaveInCache(_ episodeID:saveInCache:)`.
  // Cleared on use so subsequent calls reach the real repo.
  public nonisolated let updateSaveInCacheError = ThreadSafe<(any Error & Sendable)?>(nil)

  // One-shot error to throw from `updateSaveInCache(_ episodeIDs:saveInCache:)`.
  // Cleared on use so subsequent calls reach the real repo.
  public nonisolated let updateSaveInCacheBulkError = ThreadSafe<(any Error & Sendable)?>(nil)

  // One-shot error to throw from `episode(_:Episode.ID)`. Cleared on use so
  // subsequent calls reach the real repo.
  public nonisolated let episodeFetchError = ThreadSafe<(any Error & Sendable)?>(nil)

  // One-shot error to throw from `podcastEpisode(_:Episode.ID)`. Cleared on use
  // so subsequent calls reach the real repo.
  public nonisolated let podcastEpisodeFetchError = ThreadSafe<(any Error & Sendable)?>(nil)

  // One-shot error to throw from `podcastEpisodes(_ episodeIDs:)`. Cleared on
  // use so subsequent calls reach the real repo.
  public nonisolated let podcastEpisodesFetchError = ThreadSafe<(any Error & Sendable)?>(nil)

  // One-shot error to throw from `markSubscribed(_ podcastIDs:level:)`.
  // Cleared on use so subsequent calls reach the real repo.
  public nonisolated let markSubscribedBulkError = ThreadSafe<(any Error & Sendable)?>(nil)

  // Replaces the measured publisher transcript size when set, standing in for
  // a library too large to build in a test.
  public nonisolated let publisherTranscriptByteCountOverride = ThreadSafe<Int?>(nil)

  // `completedEpisodeFetchCount` counts episode fetches that returned, a parked
  // one only once released.
  public nonisolated let episodeFetchHold = CallHold()
  public nonisolated let completedEpisodeFetchCount = ThreadSafe<Int>(0)
  public nonisolated let podcastEpisodeFetchHold = CallHold()
  public nonisolated let cancelledPodcastEpisodeFetchCount = ThreadSafe<Int>(0)
  public nonisolated let podcastEpisodesFetchHold = CallHold()
  public nonisolated let markFinishedHold = CallHold()
  public nonisolated let downloadingFalseHold = CallHold()
  public nonisolated let downloadClaimHold = CallHold()
  public nonisolated let publisherReplacementHold = CallHold()
  public nonisolated let publisherReplacementAfterWriteHold = CallHold()
  public nonisolated let publisherTranscriptStoreAfterWriteHold = CallHold()
  public nonisolated let seriesFeedUpdateAfterWriteHold = CallHold()
  public nonisolated let updateLastUpdatesHold = CallHold()

  // Park `updateDuration`, `updateCurrentTime`, and `updatePlayback` calls before they write.
  public nonisolated let durationUpdateHold = CallHold()
  public nonisolated let currentTimeUpdateHold = CallHold()
  public nonisolated let playbackUpdateHold = CallHold()

  private var podcastEpisodeFetchBarrierRemaining = 0
  private var podcastEpisodeFetchBarrierContinuations: [CheckedContinuation<Void, Never>] = []

  let repo: any Databasing

  init(_ repo: any Databasing) {
    self.repo = repo
  }

  // MARK: - Databasing

  public nonisolated var db: any DatabaseReading { repo.db }

  // MARK: - Global Readers

  public func allPodcasts(_ filter: SQLExpression) async throws -> [Podcast] {
    try await repo.allPodcasts(filter)
  }

  public func allPodcasts(
    _ filter: SQLExpression,
    order: [SQLOrdering],
    limit: Int
  ) async throws -> [Podcast] {
    recordCall(
      methodName: "allPodcasts",
      parameters: (filter: filter, order: order, limit: limit)
    )
    return try await repo.allPodcasts(filter, order: order, limit: limit)
  }

  // MARK: - Series Readers

  public func podcast(_ podcastID: Podcast.ID) async throws -> Podcast? {
    recordCall(methodName: "podcast", parameters: podcastID)
    return try await repo.podcast(podcastID)
  }

  public func podcast(_ feedURL: FeedURL, iTunesID: ITunesPodcastID?) async throws -> Podcast? {
    recordCall(methodName: "podcast", parameters: (feedURL: feedURL, iTunesID: iTunesID))
    return try await repo.podcast(feedURL, iTunesID: iTunesID)
  }

  public func podcastSeriesDetail(_ podcastID: Podcast.ID) async throws -> PodcastSeriesDetail? {
    recordCall(methodName: "podcastSeriesDetail", parameters: podcastID)
    return try await repo.podcastSeriesDetail(podcastID)
  }

  public func podcastSeriesDetail(_ feedURL: FeedURL, iTunesID: ITunesPodcastID?) async throws
    -> PodcastSeriesDetail?
  {
    recordCall(
      methodName: "podcastSeriesDetail",
      parameters: (feedURL: feedURL, iTunesID: iTunesID)
    )
    return try await repo.podcastSeriesDetail(feedURL, iTunesID: iTunesID)
  }

  // MARK: - Episode Readers

  public func episode(_ episodeID: Episode.ID) async throws -> Episode? {
    recordCall(methodName: "episode", parameters: episodeID)
    if let injected = episodeFetchError({ error in
      let captured = error
      error = nil
      return captured
    }) {
      throw injected
    }
    let result = try await repo.episode(episodeID)
    await episodeFetchHold.park()
    completedEpisodeFetchCount { $0 += 1 }
    return result
  }

  public func transcriptionCheckpoint(_ episodeID: Episode.ID) async throws
    -> TranscriptionCheckpoint?
  {
    recordCall(methodName: "transcriptionCheckpoint", parameters: episodeID)
    return try await repo.transcriptionCheckpoint(episodeID)
  }

  public func publisherTranscriptByteCount() async throws -> Int {
    recordCall(methodName: "publisherTranscriptByteCount")
    if let override = publisherTranscriptByteCountOverride() { return override }
    return try await repo.publisherTranscriptByteCount()
  }

  public nonisolated func waitForEpisodeFetchCompleted(count: Int) async throws {
    try await Wait.until(
      { self.completedEpisodeFetchCount() >= count },
      {
        """
        Expected at least \(count) completed episode fetches, \
        got \(self.completedEpisodeFetchCount())
        """
      }
    )
  }

  public func episodesMatching(
    podcastID: Podcast.ID,
    guids: [GUID],
    mediaURLs: [MediaURL]
  ) async throws -> [Episode] {
    recordCall(
      methodName: "episodesMatching",
      parameters: (podcastID: podcastID, guids: guids, mediaURLs: mediaURLs)
    )
    return try await repo.episodesMatching(podcastID: podcastID, guids: guids, mediaURLs: mediaURLs)
  }

  public func feedMergeEpisodes(
    podcastID: Podcast.ID,
    matching mediaGUIDs: [MediaGUID]
  ) async throws -> [FeedMergeEpisode] {
    recordCall(
      methodName: "feedMergeEpisodes",
      parameters: (podcastID: podcastID, mediaGUIDs: mediaGUIDs)
    )
    let episodes = try await repo.feedMergeEpisodes(
      podcastID: podcastID,
      matching: mediaGUIDs
    )
    refreshEpisodeRowsRead { $0 += episodes.count }
    return episodes
  }

  public func podcastEpisode(_ episodeID: Episode.ID) async throws -> PodcastEpisode? {
    recordCall(methodName: "podcastEpisode", parameters: episodeID)
    if let injected = podcastEpisodeFetchError({ error in
      let captured = error
      error = nil
      return captured
    }) {
      throw injected
    }
    let result = try await repo.podcastEpisode(episodeID)
    await withTaskCancellationHandler {
      await podcastEpisodeFetchHold.park(for: episodeID)
    } onCancel: {
      cancelledPodcastEpisodeFetchCount { $0 += 1 }
    }
    guard podcastEpisodeFetchBarrierRemaining > 0 else { return result }

    podcastEpisodeFetchBarrierRemaining -= 1
    if podcastEpisodeFetchBarrierRemaining == 0 {
      let continuations = podcastEpisodeFetchBarrierContinuations
      podcastEpisodeFetchBarrierContinuations.removeAll()
      for continuation in continuations { continuation.resume() }
    } else {
      await withCheckedContinuation { continuation in
        podcastEpisodeFetchBarrierContinuations.append(continuation)
      }
    }
    return result
  }

  public func barrierNextPodcastEpisodeFetches(count: Int) {
    Assert.precondition(count > 1, "Podcast episode fetch barrier requires multiple callers")
    Assert.precondition(
      podcastEpisodeFetchBarrierRemaining == 0,
      "Podcast episode fetch barrier is already active"
    )
    podcastEpisodeFetchBarrierRemaining = count
  }

  public func podcastEpisodeDetail(_ episodeID: Episode.ID) async throws -> PodcastEpisodeDetail? {
    recordCall(methodName: "podcastEpisodeDetail", parameters: episodeID)
    return try await repo.podcastEpisodeDetail(episodeID)
  }

  public func podcastEpisodes(_ episodeIDs: [Episode.ID]) async throws -> [PodcastEpisode] {
    recordCall(methodName: "podcastEpisodes", parameters: episodeIDs)
    if let injected = podcastEpisodesFetchError({ error in
      let captured = error
      error = nil
      return captured
    }) {
      throw injected
    }
    let result = try await repo.podcastEpisodes(episodeIDs)
    await podcastEpisodesFetchHold.park()
    return result
  }

  public func podcastEpisode(
    _ mediaGUID: MediaGUID,
    feedURL: FeedURL
  ) async throws -> PodcastEpisode? {
    recordCall(methodName: "podcastEpisode", parameters: mediaGUID)
    return try await repo.podcastEpisode(mediaGUID, feedURL: feedURL)
  }

  public func latestEpisode(for podcastID: Podcast.ID) async throws -> Episode? {
    recordCall(methodName: "latestEpisode", parameters: podcastID)
    return try await repo.latestEpisode(for: podcastID)
  }

  public func unfinishedEpisode(
    for podcastID: Podcast.ID,
    preferring preferredEpisodeID: Episode.ID?
  ) async throws -> PodcastEpisode? {
    recordCall(methodName: "unfinishedEpisode", parameters: podcastID)
    return try await repo.unfinishedEpisode(for: podcastID, preferring: preferredEpisodeID)
  }

  public func cachedEpisodes() async throws -> [CachedEpisode] {
    recordCall(methodName: "cachedEpisodes")
    if let beforeCachedEpisodesFetch {
      self.beforeCachedEpisodesFetch = nil
      await beforeCachedEpisodesFetch()
    }
    return try await repo.cachedEpisodes()
  }

  public func beforeNextCachedEpisodesFetch(_ handler: @escaping @Sendable () async -> Void) {
    beforeCachedEpisodesFetch = handler
  }

  public func downloadingEpisodeIDs() async throws -> [Episode.ID] {
    recordCall(methodName: "downloadingEpisodeIDs")
    return try await repo.downloadingEpisodeIDs()
  }

  public func queuedEpisodeIDs() async throws -> [Episode.ID] {
    recordCall(methodName: "queuedEpisodeIDs")
    return try await repo.queuedEpisodeIDs()
  }

  public func episodeIDs(inPodcasts podcastIDs: [Podcast.ID]) async throws -> Set<Episode.ID> {
    recordCall(methodName: "episodeIDs", parameters: podcastIDs)
    return try await repo.episodeIDs(inPodcasts: podcastIDs)
  }

  // MARK: - Series Writers

  @discardableResult
  public func insertSeries(_ unsavedPodcastSeries: UnsavedPodcastSeries, level: Logger.Level)
    async throws -> PodcastSeries
  {
    recordCall(
      methodName: "insertSeries",
      parameters: unsavedPodcastSeries
    )
    return try await repo.insertSeries(unsavedPodcastSeries, level: level)
  }

  public func updateSeriesFromFeed(
    podcast: Podcast,
    updatedPodcast: Podcast?,
    unsavedEpisodes: [UnsavedEpisode],
    existingEpisodes: [FeedMergeEpisode]
  ) async throws -> SeriesFeedUpdate {
    recordCall(
      methodName: "updateSeriesFromFeed",
      parameters: (
        podcast: podcast,
        updatedPodcast: updatedPodcast,
        unsavedEpisodes: unsavedEpisodes,
        existingEpisodes: existingEpisodes
      )
    )
    let result = try await repo.updateSeriesFromFeed(
      podcast: podcast,
      updatedPodcast: updatedPodcast,
      unsavedEpisodes: unsavedEpisodes,
      existingEpisodes: existingEpisodes
    )
    await seriesFeedUpdateAfterWriteHold.park()
    return result
  }

  // MARK: - Podcast Writers

  @discardableResult
  public func deleteStoredPodcasts(_ podcastIDs: [Podcast.ID]) async throws -> PodcastDeletion {
    recordCall(methodName: "deleteStoredPodcasts", parameters: podcastIDs)
    let beforeDelete = beforeBulkPodcastDeleteHandler
    beforeBulkPodcastDeleteHandler = nil
    if let beforeDelete {
      try await beforeDelete()
    }
    return try await repo.deleteStoredPodcasts(podcastIDs)
  }

  // Runs `handler` once before the next bulk podcast delete reaches the real
  // repo; an error it throws fails that delete.
  public func beforeNextBulkPodcastDelete(_ handler: @escaping BeforeBulkPodcastDelete) {
    beforeBulkPodcastDeleteHandler = handler
  }

  // MARK: - Episode Writers

  @discardableResult
  public func upsertPodcastEpisodes(_ unsavedPodcastEpisodes: [UnsavedPodcastEpisode])
    async throws -> [PodcastEpisode]
  {
    recordCall(methodName: "upsertPodcastEpisodes", parameters: unsavedPodcastEpisodes)
    return try await repo.upsertPodcastEpisodes(unsavedPodcastEpisodes)
  }

  @discardableResult
  public func upsertPodcastEpisode(_ unsavedPodcastEpisode: UnsavedPodcastEpisode) async throws
    -> PodcastEpisode
  {
    recordCall(methodName: "upsertPodcastEpisode", parameters: unsavedPodcastEpisode)
    return try await repo.upsertPodcastEpisode(unsavedPodcastEpisode)
  }

  // MARK: - Episode Attribute Writers

  @discardableResult
  public func updateDuration(_ episodeID: Episode.ID, duration: CMTime) async throws -> Bool {
    recordCall(methodName: "updateDuration", parameters: (episodeID: episodeID, duration: duration))
    await durationUpdateHold.park()
    return try await repo.updateDuration(episodeID, duration: duration)
  }

  @discardableResult
  public func updateCurrentTime(_ episodeID: Episode.ID, currentTime: CMTime) async throws -> Bool {
    recordCall(
      methodName: "updateCurrentTime",
      parameters: (episodeID: episodeID, currentTime: currentTime)
    )
    if let beforeCurrentTimeUpdate {
      self.beforeCurrentTimeUpdate = nil
      await beforeCurrentTimeUpdate()
    }
    await currentTimeUpdateHold.park()
    return try await repo.updateCurrentTime(episodeID, currentTime: currentTime)
  }

  public func beforeNextCurrentTimeUpdate(_ handler: @escaping @Sendable () async -> Void) {
    beforeCurrentTimeUpdate = handler
  }

  @discardableResult
  public func updatePlayback(
    _ episodeID: Episode.ID,
    currentTime: CMTime,
    playedFrom: CMTime,
    now: Date
  ) async throws -> Bool {
    recordCall(
      methodName: "updatePlayback",
      parameters: (
        episodeID: episodeID, currentTime: currentTime, playedFrom: playedFrom, now: now
      )
    )
    await playbackUpdateHold.park()
    return try await repo.updatePlayback(
      episodeID,
      currentTime: currentTime,
      playedFrom: playedFrom,
      now: now
    )
  }

  public func claimForDownloadIfUncached(_ episodeID: Episode.ID) async throws -> Bool {
    recordCall(methodName: "claimForDownloadIfUncached", parameters: episodeID)
    let result = try await repo.claimForDownloadIfUncached(episodeID)
    await downloadClaimHold.park()
    return result
  }

  @discardableResult
  public func updateDownloading(_ episodeID: Episode.ID, downloading: Bool) async throws -> Bool {
    recordCall(
      methodName: "updateDownloading",
      parameters: (episodeID: episodeID, downloading: downloading)
    )
    let result = try await repo.updateDownloading(episodeID, downloading: downloading)
    if !downloading {
      await downloadingFalseHold.park()
    }
    return result
  }

  @discardableResult
  public func updateCachedFilename(_ episodeID: Episode.ID, cachedFilename: String?) async throws
    -> Bool
  {
    recordCall(
      methodName: "updateCachedFilename",
      parameters: (episodeID: episodeID, cachedFilename: cachedFilename)
    )
    return try await repo.updateCachedFilename(episodeID, cachedFilename: cachedFilename)
  }

  @discardableResult
  public func updateTranscript(_ episodeID: Episode.ID, transcript: String?) async throws -> Bool {
    recordCall(
      methodName: "updateTranscript",
      parameters: (episodeID: episodeID, transcript: transcript)
    )
    return try await repo.updateTranscript(episodeID, transcript: transcript)
  }

  public func storeTranscriptIfAbsent(
    _ episodeID: Episode.ID,
    transcript: Transcript,
    publisherSource: PublisherTranscriptReference?
  ) async throws -> Bool {
    recordCall(
      methodName: "storeTranscriptIfAbsent",
      parameters: (
        episodeID: episodeID,
        transcript: transcript,
        publisherSource: publisherSource
      )
    )
    let stored = try await repo.storeTranscriptIfAbsent(
      episodeID,
      transcript: transcript,
      publisherSource: publisherSource
    )
    if publisherSource != nil, stored {
      await publisherTranscriptStoreAfterWriteHold.park()
    }
    return stored
  }

  public func replacePublisherTranscript(
    _ episodeID: Episode.ID,
    with transcript: Transcript
  ) async throws -> PublisherTranscriptReplacementResult {
    recordCall(
      methodName: "replacePublisherTranscript",
      parameters: (episodeID: episodeID, transcript: transcript)
    )
    await publisherReplacementHold.park()
    let result = try await repo.replacePublisherTranscript(
      episodeID,
      with: transcript
    )
    if case .replaced = result {
      await publisherReplacementAfterWriteHold.park()
    }
    return result
  }

  public func storePublisherTranscriptIfReferencesCurrent(
    _ episodeID: Episode.ID,
    imported: PublisherTranscriptImport,
    expectedReferences: [PublisherTranscriptReference]
  ) async throws -> Bool {
    recordCall(
      methodName: "storePublisherTranscriptIfReferencesCurrent",
      parameters: (
        episodeID: episodeID,
        imported: imported,
        expectedReferences: expectedReferences
      )
    )
    let stored = try await repo.storePublisherTranscriptIfReferencesCurrent(
      episodeID,
      imported: imported,
      expectedReferences: expectedReferences
    )
    if stored {
      await publisherTranscriptStoreAfterWriteHold.park()
    }
    return stored
  }

  public func storePublisherTranscriptIfDemandCurrent(
    _ episodeID: Episode.ID,
    imported: PublisherTranscriptImport,
    expectedReferences: [PublisherTranscriptReference]
  ) async throws -> Bool {
    recordCall(
      methodName: "storePublisherTranscriptIfDemandCurrent",
      parameters: (
        episodeID: episodeID,
        imported: imported,
        expectedReferences: expectedReferences
      )
    )
    let stored = try await repo.storePublisherTranscriptIfDemandCurrent(
      episodeID,
      imported: imported,
      expectedReferences: expectedReferences
    )
    if stored {
      await publisherTranscriptStoreAfterWriteHold.park()
    }
    return stored
  }

  public func saveTranscriptionCheckpoint(
    _ checkpoint: TranscriptionCheckpoint,
    for episodeID: Episode.ID
  ) async throws {
    recordCall(
      methodName: "saveTranscriptionCheckpoint",
      parameters: (checkpoint: checkpoint, episodeID: episodeID)
    )
    try await repo.saveTranscriptionCheckpoint(checkpoint, for: episodeID)
  }

  public func deleteTranscriptionCheckpoint(for episodeID: Episode.ID) async throws {
    recordCall(methodName: "deleteTranscriptionCheckpoint", parameters: episodeID)
    try await repo.deleteTranscriptionCheckpoint(for: episodeID)
  }

  @discardableResult
  public func updateSaveInCache(_ episodeID: Episode.ID, saveInCache: Bool) async throws -> Bool {
    recordCall(
      methodName: "updateSaveInCache",
      parameters: (episodeID: episodeID, saveInCache: saveInCache)
    )
    if let injected = updateSaveInCacheError({ error in
      let captured = error
      error = nil
      return captured
    }) {
      throw injected
    }
    return try await repo.updateSaveInCache(episodeID, saveInCache: saveInCache)
  }

  @discardableResult
  public func updateSaveInCache(_ episodeIDs: [Episode.ID], saveInCache: Bool) async throws -> Int {
    recordCall(
      methodName: "updateSaveInCache",
      parameters: (episodeIDs: episodeIDs, saveInCache: saveInCache)
    )
    if let injected = updateSaveInCacheBulkError({ error in
      let captured = error
      error = nil
      return captured
    }) {
      throw injected
    }
    return try await repo.updateSaveInCache(episodeIDs, saveInCache: saveInCache)
  }

  @discardableResult
  public func updateRating(_ episodeIDs: [Episode.ID], rating: EpisodeRating?) async throws -> Int {
    recordCall(
      methodName: "updateRating",
      parameters: (episodeIDs: episodeIDs, rating: rating)
    )
    return try await repo.updateRating(episodeIDs, rating: rating)
  }

  @discardableResult
  public func updateRating(_ episodeID: Episode.ID, rating: EpisodeRating?) async throws -> Bool {
    recordCall(
      methodName: "updateRating",
      parameters: (episodeID: episodeID, rating: rating)
    )
    return try await updateRating([episodeID], rating: rating) > 0
  }

  @discardableResult
  public func markFinished(_ episodeIDs: [Episode.ID], finishDate: FinishDateUpdate) async throws
    -> Int
  {
    recordCall(methodName: "markFinished", parameters: episodeIDs)
    return try await repo.markFinished(episodeIDs, finishDate: finishDate)
  }

  @discardableResult
  public func markFinished(_ episodeID: Episode.ID, finishDate: FinishDateUpdate) async throws
    -> Bool
  {
    recordCall(methodName: "markFinished", parameters: episodeID)
    await markFinishedHold.park()
    let marked = try await markFinished([episodeID], finishDate: finishDate) > 0
    let afterMarkFinished = afterMarkFinishedHandler
    afterMarkFinishedHandler = nil
    if let afterMarkFinished {
      await afterMarkFinished(episodeID)
    }
    return marked
  }

  public func afterNextMarkFinished(_ handler: @escaping AfterMarkFinished) {
    afterMarkFinishedHandler = handler
  }

  @discardableResult
  public func markSubscribed(_ podcastIDs: [Podcast.ID], level: Logger.Level) async throws -> Int {
    recordCall(methodName: "markSubscribed", parameters: podcastIDs)
    if let injected = markSubscribedBulkError({ error in
      let captured = error
      error = nil
      return captured
    }) {
      throw injected
    }
    return try await repo.markSubscribed(podcastIDs, level: level)
  }

  @discardableResult
  public func markSubscribed(_ podcastID: Podcast.ID, level: Logger.Level) async throws -> Bool {
    recordCall(methodName: "markSubscribed", parameters: podcastID)
    return try await repo.markSubscribed(podcastID, level: level)
  }

  @discardableResult
  public func markUnsubscribed(_ podcastIDs: [Podcast.ID]) async throws -> Int {
    recordCall(methodName: "markUnsubscribed", parameters: podcastIDs)
    return try await repo.markUnsubscribed(podcastIDs)
  }

  @discardableResult
  public func markUnsubscribed(_ podcastID: Podcast.ID) async throws -> Bool {
    recordCall(methodName: "markUnsubscribed", parameters: podcastID)
    return try await repo.markUnsubscribed(podcastID)
  }

  @discardableResult
  public func updateITunesID(_ podcastID: Podcast.ID, iTunesID: ITunesPodcastID) async throws
    -> Bool
  {
    recordCall(
      methodName: "updateITunesID",
      parameters: (podcastID: podcastID, iTunesID: iTunesID)
    )
    return try await repo.updateITunesID(podcastID, iTunesID: iTunesID)
  }

  public func updateLastUpdates(
    _ refreshes: [(id: Podcast.ID, lastUpdate: Date, feedValidators: HTTPValidators?)]
  ) async throws {
    recordCall(methodName: "updateLastUpdates", parameters: refreshes)
    await updateLastUpdatesHold.park()
    try await repo.updateLastUpdates(refreshes)
  }

  public func recordRefreshFailures(
    _ failures: [(id: Podcast.ID, failureCount: Int, backoffUntil: Date)]
  ) async throws {
    recordCall(methodName: "recordRefreshFailures", parameters: failures)
    try await repo.recordRefreshFailures(failures)
  }

  @discardableResult
  public func updatePodcastSettings(_ podcastID: Podcast.ID, _ settings: PodcastSettings)
    async throws
    -> Bool
  {
    recordCall(
      methodName: "updatePodcastSettings",
      parameters: (podcastID: podcastID, settings: settings)
    )
    return try await repo.updatePodcastSettings(podcastID, settings)
  }
}
