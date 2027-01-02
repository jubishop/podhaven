// Copyright Justin Bishop, 2025

public import CoreMedia
public import Foundation
public import GRDB
public import Logging
public import Tagged

public enum FinishDateUpdate: Sendable {
  case keepExisting
  case now
}

public protocol Databasing: Sendable {
  var db: any DatabaseReading { get }

  // MARK: - Global Readers

  func allPodcasts(_ filter: SQLExpression) async throws -> [Podcast]
  func allPodcasts(_ filter: SQLExpression, order: [SQLOrdering], limit: Int) async throws
    -> [Podcast]

  // MARK: - Series Readers

  func podcast(_ podcastID: Podcast.ID) async throws -> Podcast?
  func podcast(_ feedURL: FeedURL, iTunesID: ITunesPodcastID?) async throws -> Podcast?

  // MARK: - Series Detail Readers

  func podcastSeriesDetail(_ podcastID: Podcast.ID) async throws -> PodcastSeriesDetail?
  func podcastSeriesDetail(_ feedURL: FeedURL, iTunesID: ITunesPodcastID?) async throws
    -> PodcastSeriesDetail?

  // MARK: - Episode Readers

  func episode(_ episodeID: Episode.ID) async throws -> Episode?
  func transcriptionCheckpoint(_ episodeID: Episode.ID) async throws
    -> TranscriptionCheckpoint?
  func publisherTranscriptByteCount() async throws -> Int
  func episodesMatching(
    podcastID: Podcast.ID,
    guids: [GUID],
    mediaURLs: [MediaURL]
  ) async throws -> [Episode]
  func feedMergeEpisodes(
    podcastID: Podcast.ID,
    matching mediaGUIDs: [MediaGUID]
  ) async throws -> [FeedMergeEpisode]
  func podcastEpisode(_ episodeID: Episode.ID) async throws -> PodcastEpisode?
  func podcastEpisodeDetail(_ episodeID: Episode.ID) async throws -> PodcastEpisodeDetail?
  func podcastEpisodes(_ episodeIDs: [Episode.ID]) async throws -> [PodcastEpisode]
  func podcastEpisode(_ mediaGUID: MediaGUID, feedURL: FeedURL) async throws -> PodcastEpisode?
  func latestEpisode(for podcastID: Podcast.ID) async throws -> Episode?
  func unfinishedEpisode(for podcastID: Podcast.ID, preferring preferredEpisodeID: Episode.ID?)
    async throws -> PodcastEpisode?
  func cachedEpisodes() async throws -> [CachedEpisode]
  func downloadingEpisodeIDs() async throws -> [Episode.ID]
  func queuedEpisodeIDs() async throws -> [Episode.ID]
  func episodeIDs(inPodcasts podcastIDs: [Podcast.ID]) async throws -> Set<Episode.ID>

  // MARK: - Series Writers

  @discardableResult
  func insertSeries(_ unsavedPodcastSeries: UnsavedPodcastSeries, level: Logger.Level)
    async throws -> PodcastSeries

  @discardableResult
  func updateSeriesFromFeed(
    podcast: Podcast,
    updatedPodcast: Podcast?,
    unsavedEpisodes: [UnsavedEpisode],
    existingEpisodes: [FeedMergeEpisode]
  ) async throws -> SeriesFeedUpdate

  // MARK: - Podcast Writers

  // Deletes only what the database holds. The app's `PodcastDeleter` also stops what uses the
  // podcasts' episodes, and removes their files.
  @discardableResult
  func deleteStoredPodcasts(_ podcastIDs: [Podcast.ID]) async throws -> PodcastDeletion

  // MARK: - Tag Writers

  @discardableResult
  func insertTag(_ unsavedTag: UnsavedTag) async throws -> Tag

  @discardableResult
  func updateTag(_ tagID: Tag.ID, name: String, icon: LucideIcon) async throws -> Bool

  @discardableResult
  func deleteTag(_ tagID: Tag.ID) async throws -> Bool

  func addTag(_ tagID: Tag.ID, to podcastID: Podcast.ID) async throws

  @discardableResult
  func removeTag(_ tagID: Tag.ID, from podcastID: Podcast.ID) async throws -> Bool

  func addTag(_ tagID: Tag.ID, toPodcasts podcastIDs: [Podcast.ID]) async throws

  @discardableResult
  func removeTag(_ tagID: Tag.ID, fromPodcasts podcastIDs: [Podcast.ID]) async throws -> Int

  func addTag(_ tagID: Tag.ID, to episodeID: Episode.ID) async throws

  @discardableResult
  func removeTag(_ tagID: Tag.ID, from episodeID: Episode.ID) async throws -> Bool

  func addTag(_ tagID: Tag.ID, toEpisodes episodeIDs: [Episode.ID]) async throws

  @discardableResult
  func removeTag(_ tagID: Tag.ID, fromEpisodes episodeIDs: [Episode.ID]) async throws -> Int

  // MARK: - Episode Writers

  @discardableResult
  func upsertPodcastEpisodes(_ unsavedPodcastEpisodes: [UnsavedPodcastEpisode])
    async throws -> [PodcastEpisode]

  @discardableResult
  func upsertPodcastEpisode(_ unsavedPodcastEpisode: UnsavedPodcastEpisode) async throws
    -> PodcastEpisode

  // MARK: - Episode Attribute Writers

  @discardableResult
  func updateDuration(_ episodeID: Episode.ID, duration: CMTime) async throws -> Bool

  @discardableResult
  func updateCurrentTime(_ episodeID: Episode.ID, currentTime: CMTime) async throws -> Bool

  @discardableResult
  func updatePlayback(
    _ episodeID: Episode.ID,
    currentTime: CMTime,
    playedFrom: CMTime,
    now: Date
  ) async throws -> Bool

  func claimForDownloadIfUncached(_ episodeID: Episode.ID) async throws -> Bool

  @discardableResult
  func updateDownloading(_ episodeID: Episode.ID, downloading: Bool) async throws -> Bool

  @discardableResult
  func updateCachedFilename(_ episodeID: Episode.ID, cachedFilename: String?) async throws -> Bool

  @discardableResult
  func updateTranscript(_ episodeID: Episode.ID, transcript: String?) async throws -> Bool

  func storeTranscriptIfAbsent(
    _ episodeID: Episode.ID,
    transcript: Transcript,
    publisherSource: PublisherTranscriptReference?
  ) async throws -> Bool

  func replacePublisherTranscript(
    _ episodeID: Episode.ID,
    with transcript: Transcript
  ) async throws -> PublisherTranscriptReplacementResult

  func storePublisherTranscriptIfReferencesCurrent(
    _ episodeID: Episode.ID,
    imported: PublisherTranscriptImport,
    expectedReferences: [PublisherTranscriptReference]
  ) async throws -> Bool

  func storePublisherTranscriptIfDemandCurrent(
    _ episodeID: Episode.ID,
    imported: PublisherTranscriptImport,
    expectedReferences: [PublisherTranscriptReference]
  ) async throws -> Bool

  func saveTranscriptionCheckpoint(
    _ checkpoint: TranscriptionCheckpoint,
    for episodeID: Episode.ID
  ) async throws

  func deleteTranscriptionCheckpoint(for episodeID: Episode.ID) async throws

  @discardableResult
  func updateSaveInCache(_ episodeID: Episode.ID, saveInCache: Bool) async throws -> Bool

  @discardableResult
  func updateSaveInCache(_ episodeIDs: [Episode.ID], saveInCache: Bool) async throws -> Int

  @discardableResult
  func updateRating(_ episodeIDs: [Episode.ID], rating: EpisodeRating?) async throws -> Int

  @discardableResult
  func updateRating(_ episodeID: Episode.ID, rating: EpisodeRating?) async throws -> Bool

  @discardableResult
  func markFinished(_ episodeIDs: [Episode.ID], finishDate: FinishDateUpdate) async throws -> Int

  @discardableResult
  func markFinished(_ episodeID: Episode.ID, finishDate: FinishDateUpdate) async throws -> Bool

  @discardableResult
  func markSubscribed(_ podcastIDs: [Podcast.ID], level: Logger.Level) async throws -> Int

  @discardableResult
  func markSubscribed(_ podcastID: Podcast.ID, level: Logger.Level) async throws -> Bool

  @discardableResult
  func markUnsubscribed(_ podcastIDs: [Podcast.ID]) async throws -> Int

  @discardableResult
  func markUnsubscribed(_ podcastID: Podcast.ID) async throws -> Bool

  @discardableResult
  func updateITunesID(_ podcastID: Podcast.ID, iTunesID: ITunesPodcastID) async throws -> Bool

  func updateLastUpdates(
    _ refreshes: [(id: Podcast.ID, lastUpdate: Date, feedValidators: HTTPValidators?)]
  ) async throws

  func recordRefreshFailures(
    _ failures: [(id: Podcast.ID, failureCount: Int, backoffUntil: Date)]
  ) async throws

  @discardableResult
  func updatePodcastSettings(_ podcastID: Podcast.ID, _ settings: PodcastSettings) async throws
    -> Bool
}

extension Databasing {
  public func podcast(_ feedURL: FeedURL) async throws -> Podcast? {
    try await podcast(feedURL, iTunesID: nil)
  }

  @discardableResult
  public func insertSeries(_ unsavedPodcastSeries: UnsavedPodcastSeries) async throws
    -> PodcastSeries
  {
    try await insertSeries(unsavedPodcastSeries, level: .debug)
  }

  @discardableResult
  public func markFinished(_ episodeIDs: [Episode.ID]) async throws -> Int {
    try await markFinished(episodeIDs, finishDate: .keepExisting)
  }

  @discardableResult
  public func markFinished(_ episodeID: Episode.ID) async throws -> Bool {
    try await markFinished(episodeID, finishDate: .keepExisting)
  }

  @discardableResult
  public func markSubscribed(_ podcastIDs: [Podcast.ID]) async throws -> Int {
    try await markSubscribed(podcastIDs, level: .debug)
  }

  @discardableResult
  public func markSubscribed(_ podcastID: Podcast.ID) async throws -> Bool {
    try await markSubscribed(podcastID, level: .debug)
  }
}
