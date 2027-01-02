// Copyright Justin Bishop, 2026

public import Foundation
public import GRDB
public import IdentifiedCollections
public import Tagged

// Mirror of `Observatory`'s public API. Carved out so tests can stand in a
// `FakeObservatory` (recording calls, scripting throws/values, etc.) the
// same way `Databasing` enables `FakeRepo` and `Queueing` enables
// `FakeQueue`. Callers should depend on `any Observing`, never the
// concrete `Observatory`, so the test seam is consistent.
//
// Each requirement spells out every parameter explicitly because protocol
// requirements can't carry default values. The convenience extension below
// re-introduces the defaults via fewer-parameter overloads that delegate
// down to the requirements.
public protocol Observing: Sendable {
  // MARK: - Podcasts

  func podcasts(_ filter: SQLExpression, limit: Int) -> AsyncValueObservation<[Podcast]>
  func podcasts(_ feedURLs: [FeedURL], limit: Int) -> AsyncValueObservation<[Podcast]>
  func podcastCounts() -> AsyncValueObservation<PodcastCounts>
  func podcastsWithEpisodeMetadata(
    _ filter: @escaping PodcastFilter,
    limit: Int
  ) -> AsyncValueObservation<[PodcastWithEpisodeMetadata<Podcast>]>
  func podcastsWithEpisodeMetadata(
    _ feedURLs: [FeedURL],
    iTunesIDs: [ITunesPodcastID],
    limit: Int
  ) -> AsyncValueObservation<[PodcastWithEpisodeMetadata<Podcast>]>

  // MARK: - Listable Podcasts

  func listablePodcastsWithEpisodeMetadata(
    _ filter: @escaping PodcastFilter,
    limit: Int
  ) -> AsyncValueObservation<[PodcastWithEpisodeMetadata<ListablePodcast>]>
  func listablePodcastsWithEpisodeMetadata(
    _ feedURLs: [FeedURL],
    iTunesIDs: [ITunesPodcastID],
    limit: Int
  ) -> AsyncValueObservation<[PodcastWithEpisodeMetadata<ListablePodcast>]>

  // MARK: - Listable PodcastEpisodes

  func listablePodcastEpisodes(
    filter: SQLExpression,
    order: SQLOrdering?,
    limit: Int
  ) -> SettledPlaybackObservation<[ListablePodcastEpisode]>

  // MARK: - Episodes

  func episodeIDs(filter: SQLExpression) -> AsyncValueObservation<[Episode.ID]>

  // MARK: - Queue

  func queuedPodcastEpisodes(limit: Int) -> SettledPlaybackObservation<[ListablePodcastEpisode]>

  // MARK: - Tags

  func tags() -> AsyncValueObservation<IdentifiedArrayOf<Tag>>
  func podcastCountsByTag() -> AsyncValueObservation<[Tag.ID: Int]>
  func episodeCountsByTag() -> AsyncValueObservation<[Tag.ID: Int]>

  // MARK: - Smart Lists

  func smartLists() -> AsyncValueObservation<[SmartList]>
  func smartList(_ id: SmartList.ID) -> AsyncValueObservation<SmartList?>
  func smartListUnreadCounts() -> AsyncValueObservation<[SmartList.ID: Int]>

  // MARK: - On Deck

  func onDeck(_ episodeID: Episode.ID) -> AsyncValueObservation<OnDeck?>

  // MARK: - Singular Observations

  func podcastSeriesDetail(_ podcastID: Podcast.ID)
    -> SettledPlaybackObservation<PodcastSeriesDetail?>
  func podcastEpisodeDetail(_ episodeID: Episode.ID)
    -> SettledPlaybackObservation<PodcastEpisodeDetailWithTags?>
  func transcript(_ episodeID: Episode.ID) -> AsyncValueObservation<EpisodeTranscript?>
  func transcriptionCheckpoint(_ episodeID: Episode.ID)
    -> AsyncValueObservation<TranscriptionCheckpoint?>

  // MARK: - Recommendations

  func embeddedCandidateEpisodes(filter: SQLExpression) -> AsyncValueObservation<[CandidateEpisode]>
  func scoringContextInputsWithoutPartialSignals(
    pipelineVersion: EmbeddingPipelineVersion
  ) -> AsyncValueObservation<ScoringContextInputs>
  func embeddingWorkSignal() -> AsyncValueObservation<
    (
      latestEpisodeContentUpdate: Date?,
      latestPodcastContentUpdate: Date?
    )
  >
}

// MARK: - Defaulted Convenience Overloads

// Each overload has a strictly smaller parameter list than its requirement
// so the two coexist as distinct signatures.
extension Observing {
  // Podcasts

  public func podcasts(_ filter: SQLExpression) -> AsyncValueObservation<[Podcast]> {
    podcasts(filter, limit: Int.max)
  }

  public func podcasts(_ feedURLs: [FeedURL]) -> AsyncValueObservation<[Podcast]> {
    podcasts(feedURLs, limit: Int.max)
  }

  // PodcastsWithEpisodeMetadata (filter form)

  public func podcastsWithEpisodeMetadata()
    -> AsyncValueObservation<[PodcastWithEpisodeMetadata<Podcast>]>
  {
    podcastsWithEpisodeMetadata({ $0 }, limit: Int.max)
  }

  public func podcastsWithEpisodeMetadata(
    _ filter: @escaping PodcastFilter
  ) -> AsyncValueObservation<[PodcastWithEpisodeMetadata<Podcast>]> {
    podcastsWithEpisodeMetadata(filter, limit: Int.max)
  }

  // PodcastsWithEpisodeMetadata (feedURLs form)

  public func podcastsWithEpisodeMetadata(
    _ feedURLs: [FeedURL]
  ) -> AsyncValueObservation<[PodcastWithEpisodeMetadata<Podcast>]> {
    podcastsWithEpisodeMetadata(feedURLs, iTunesIDs: [], limit: Int.max)
  }

  public func podcastsWithEpisodeMetadata(
    _ feedURLs: [FeedURL],
    iTunesIDs: [ITunesPodcastID]
  ) -> AsyncValueObservation<[PodcastWithEpisodeMetadata<Podcast>]> {
    podcastsWithEpisodeMetadata(feedURLs, iTunesIDs: iTunesIDs, limit: Int.max)
  }

  public func podcastsWithEpisodeMetadata(
    _ feedURLs: [FeedURL],
    limit: Int
  ) -> AsyncValueObservation<[PodcastWithEpisodeMetadata<Podcast>]> {
    podcastsWithEpisodeMetadata(feedURLs, iTunesIDs: [], limit: limit)
  }

  // ListablePodcastsWithEpisodeMetadata (filter form)

  public func listablePodcastsWithEpisodeMetadata()
    -> AsyncValueObservation<[PodcastWithEpisodeMetadata<ListablePodcast>]>
  {
    listablePodcastsWithEpisodeMetadata({ $0 }, limit: Int.max)
  }

  public func listablePodcastsWithEpisodeMetadata(
    _ filter: @escaping PodcastFilter
  ) -> AsyncValueObservation<[PodcastWithEpisodeMetadata<ListablePodcast>]> {
    listablePodcastsWithEpisodeMetadata(filter, limit: Int.max)
  }

  // ListablePodcastsWithEpisodeMetadata (feedURLs form)

  public func listablePodcastsWithEpisodeMetadata(
    _ feedURLs: [FeedURL]
  ) -> AsyncValueObservation<[PodcastWithEpisodeMetadata<ListablePodcast>]> {
    listablePodcastsWithEpisodeMetadata(feedURLs, iTunesIDs: [], limit: Int.max)
  }

  public func listablePodcastsWithEpisodeMetadata(
    _ feedURLs: [FeedURL],
    iTunesIDs: [ITunesPodcastID]
  ) -> AsyncValueObservation<[PodcastWithEpisodeMetadata<ListablePodcast>]> {
    listablePodcastsWithEpisodeMetadata(feedURLs, iTunesIDs: iTunesIDs, limit: Int.max)
  }

  public func listablePodcastsWithEpisodeMetadata(
    _ feedURLs: [FeedURL],
    limit: Int
  ) -> AsyncValueObservation<[PodcastWithEpisodeMetadata<ListablePodcast>]> {
    listablePodcastsWithEpisodeMetadata(feedURLs, iTunesIDs: [], limit: limit)
  }

  // ListablePodcastEpisodes

  public func listablePodcastEpisodes(
    filter: SQLExpression
  ) -> SettledPlaybackObservation<[ListablePodcastEpisode]> {
    listablePodcastEpisodes(filter: filter, order: nil, limit: Int.max)
  }

  public func listablePodcastEpisodes(
    filter: SQLExpression,
    order: SQLOrdering?
  ) -> SettledPlaybackObservation<[ListablePodcastEpisode]> {
    listablePodcastEpisodes(filter: filter, order: order, limit: Int.max)
  }

  public func listablePodcastEpisodes(
    filter: SQLExpression,
    limit: Int
  ) -> SettledPlaybackObservation<[ListablePodcastEpisode]> {
    listablePodcastEpisodes(filter: filter, order: nil, limit: limit)
  }

  // Queue

  public func queuedPodcastEpisodes() -> SettledPlaybackObservation<[ListablePodcastEpisode]> {
    queuedPodcastEpisodes(limit: Int.max)
  }
}
