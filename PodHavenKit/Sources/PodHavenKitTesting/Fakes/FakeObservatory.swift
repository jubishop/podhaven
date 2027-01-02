// Copyright Justin Bishop, 2026

public import FactoryKit
public import Foundation
public import GRDB
public import IdentifiedCollections
public import PodHavenData
public import PodHavenKit
public import Tagged

extension Container {
  public var fakeObservatory: Factory<FakeObservatory> {
    Factory(self) { FakeObservatory(self.makeObservatory()) }.scope(.cached)
  }
}

public struct FakeObservatory: Sendable, FakeCallable, Observing {
  public let callOrder = ThreadSafe<Int>(0)
  public let callsByType = ThreadSafe<[ObjectIdentifier: [any MethodCalling]]>([:])

  // Optional override for
  // scoringContextInputsWithoutPartialSignals(pipelineVersion:). Each call
  // pops one entry off the front of the script; once the script is empty the
  // fake falls through to the wrapped real observatory. Tests use
  // this to inject an observation that throws on iteration so the engine's
  // retry loop has something to recover from.
  public let scoringContextInputsScript = ThreadSafe<
    [@Sendable () -> AsyncValueObservation<ScoringContextInputs>]
  >([])

  // Same shape as `scoringContextInputsScript` but for podcastEpisodeDetail.
  public let podcastEpisodeDetailScript = ThreadSafe<
    [@Sendable (Episode.ID) -> AsyncValueObservation<PodcastEpisodeDetailWithTags?>]
  >([])

  public let transcriptionCheckpointScript = ThreadSafe<
    [@Sendable (Episode.ID) -> AsyncValueObservation<TranscriptionCheckpoint?>]
  >([])

  // Same shape as `scoringContextInputsScript` but for podcastSeriesDetail.
  public let podcastSeriesDetailScript = ThreadSafe<
    [@Sendable (Podcast.ID) -> AsyncValueObservation<PodcastSeriesDetail?>]
  >([])

  public let embeddedCandidateEpisodesScript = ThreadSafe<
    [@Sendable () -> AsyncValueObservation<[CandidateEpisode]>]
  >([])

  public let episodeIDsScript = ThreadSafe<
    [@Sendable () -> AsyncValueObservation<[Episode.ID]>]
  >([])

  public let embeddingWorkSignalScript = ThreadSafe<
    [@Sendable () -> AsyncValueObservation<
      (
        latestEpisodeContentUpdate: Date?,
        latestPodcastContentUpdate: Date?
      )
    >]
  >([])

  private struct HeldDelivery: Sendable {
    private struct State: Sendable {
      var armed: DispatchQueue?
      var active: DispatchQueue?
    }

    private let label: String
    private let state = ThreadSafe(State())

    init(label: String) {
      self.label = label
    }

    func holdNext() {
      let queue = DispatchQueue(label: label)
      queue.suspend()
      release()
      state { state in
        state.armed = queue
      }
    }

    func takeArmedQueue() -> DispatchQueue? {
      state { state in
        let queueToUse = state.armed
        state.armed = nil
        state.active = queueToUse
        return queueToUse
      }
    }

    func release() {
      guard
        let queue = state({ state in
          let queueToRelease = state.active ?? state.armed
          state.active = nil
          state.armed = nil
          return queueToRelease
        })
      else { return }
      queue.resume()
    }
  }
  private let heldListablePodcastEpisodes = HeldDelivery(
    label: "FakeObservatory.listablePodcastEpisodes.hold"
  )
  private let heldQueuedPodcastEpisodes = HeldDelivery(
    label: "FakeObservatory.queuedPodcastEpisodes.hold"
  )

  private let observatory: any Observing

  init(_ observatory: any Observing) {
    self.observatory = observatory
  }

  // MARK: - Podcasts

  public func podcasts(_ filter: SQLExpression, limit: Int) -> AsyncValueObservation<[Podcast]> {
    recordCall(methodName: "podcasts(filter:limit:)", parameters: limit)
    return observatory.podcasts(filter, limit: limit)
  }

  public func podcasts(_ feedURLs: [FeedURL], limit: Int) -> AsyncValueObservation<[Podcast]> {
    recordCall(
      methodName: "podcasts(feedURLs:limit:)",
      parameters: (feedURLs: feedURLs, limit: limit)
    )
    return observatory.podcasts(feedURLs, limit: limit)
  }

  public func podcastCounts() -> AsyncValueObservation<PodcastCounts> {
    recordCall(methodName: "podcastCounts", parameters: ())
    return observatory.podcastCounts()
  }

  public func podcastsWithEpisodeMetadata(
    _ filter: @escaping PodcastFilter,
    limit: Int
  ) -> AsyncValueObservation<[PodcastWithEpisodeMetadata<Podcast>]> {
    recordCall(methodName: "podcastsWithEpisodeMetadata(filter:limit:)", parameters: limit)
    return observatory.podcastsWithEpisodeMetadata(filter, limit: limit)
  }

  public func podcastsWithEpisodeMetadata(
    _ feedURLs: [FeedURL],
    iTunesIDs: [ITunesPodcastID],
    limit: Int
  ) -> AsyncValueObservation<[PodcastWithEpisodeMetadata<Podcast>]> {
    recordCall(
      methodName: "podcastsWithEpisodeMetadata(feedURLs:iTunesIDs:limit:)",
      parameters: (feedURLs: feedURLs, iTunesIDs: iTunesIDs, limit: limit)
    )
    return observatory.podcastsWithEpisodeMetadata(feedURLs, iTunesIDs: iTunesIDs, limit: limit)
  }

  // MARK: - Listable Podcasts

  public func listablePodcastsWithEpisodeMetadata(
    _ filter: @escaping PodcastFilter,
    limit: Int
  ) -> AsyncValueObservation<[PodcastWithEpisodeMetadata<ListablePodcast>]> {
    recordCall(
      methodName: "listablePodcastsWithEpisodeMetadata(filter:limit:)",
      parameters: limit
    )
    return observatory.listablePodcastsWithEpisodeMetadata(filter, limit: limit)
  }

  public func listablePodcastsWithEpisodeMetadata(
    _ feedURLs: [FeedURL],
    iTunesIDs: [ITunesPodcastID],
    limit: Int
  ) -> AsyncValueObservation<[PodcastWithEpisodeMetadata<ListablePodcast>]> {
    recordCall(
      methodName: "listablePodcastsWithEpisodeMetadata(feedURLs:iTunesIDs:limit:)",
      parameters: (feedURLs: feedURLs, iTunesIDs: iTunesIDs, limit: limit)
    )
    return observatory.listablePodcastsWithEpisodeMetadata(
      feedURLs,
      iTunesIDs: iTunesIDs,
      limit: limit
    )
  }

  // MARK: - Listable PodcastEpisodes

  public func listablePodcastEpisodes(
    filter: SQLExpression,
    order: SQLOrdering?,
    limit: Int
  ) -> SettledPlaybackObservation<[ListablePodcastEpisode]> {
    recordCall(methodName: "listablePodcastEpisodes(filter:order:limit:)", parameters: limit)
    if let queue = heldListablePodcastEpisodes.takeArmedQueue() {
      return listablePodcastEpisodes(filter: filter, order: order, limit: limit, deliveredOn: queue)
    }
    return observatory.listablePodcastEpisodes(filter: filter, order: order, limit: limit)
  }

  public func holdNextListablePodcastEpisodesDelivery() {
    heldListablePodcastEpisodes.holdNext()
  }

  public func releaseHeldListablePodcastEpisodesDelivery() {
    heldListablePodcastEpisodes.release()
  }

  private func listablePodcastEpisodes(
    filter: SQLExpression,
    order: SQLOrdering?,
    limit: Int,
    deliveredOn queue: DispatchQueue
  ) -> SettledPlaybackObservation<[ListablePodcastEpisode]> {
    let db = Container.shared.appDB().unsafeTestDB
    return SettledPlaybackObservation(
      observe: {
        ValueObservation
          .tracking { db in
            try ListablePodcastEpisode
              .request(filter: filter, order: order, limit: limit)
              .fetchAll(db)
          }
          .removeDuplicates()
          .values(in: db, scheduling: .async(onQueue: queue))
      },
      refreshes: { [] }
    )
  }

  // MARK: - Episodes

  public func episodeIDs(filter: SQLExpression) -> AsyncValueObservation<[Episode.ID]> {
    recordCall(methodName: "episodeIDs", parameters: ())
    var script = episodeIDsScript()
    if let next = script.first {
      script.removeFirst()
      episodeIDsScript(script)
      return next()
    }
    return observatory.episodeIDs(filter: filter)
  }

  // MARK: - Queue

  public func queuedPodcastEpisodes(limit: Int) -> SettledPlaybackObservation<
    [ListablePodcastEpisode]
  > {
    recordCall(methodName: "queuedPodcastEpisodes", parameters: limit)
    if let queue = heldQueuedPodcastEpisodes.takeArmedQueue() {
      return listablePodcastEpisodes(
        filter: Episode.queued,
        order: Episode.Columns.queueOrder.asc,
        limit: limit,
        deliveredOn: queue
      )
    }
    return observatory.queuedPodcastEpisodes(limit: limit)
  }

  public func holdNextQueuedPodcastEpisodesDelivery() {
    heldQueuedPodcastEpisodes.holdNext()
  }

  public func releaseHeldQueuedPodcastEpisodesDelivery() {
    heldQueuedPodcastEpisodes.release()
  }

  // MARK: - Tags

  public func tags() -> AsyncValueObservation<IdentifiedArrayOf<Tag>> {
    recordCall(methodName: "tags", parameters: ())
    return observatory.tags()
  }

  public func podcastCountsByTag() -> AsyncValueObservation<[Tag.ID: Int]> {
    recordCall(methodName: "podcastCountsByTag", parameters: ())
    return observatory.podcastCountsByTag()
  }

  public func episodeCountsByTag() -> AsyncValueObservation<[Tag.ID: Int]> {
    recordCall(methodName: "episodeCountsByTag", parameters: ())
    return observatory.episodeCountsByTag()
  }

  // MARK: - Smart Lists

  public func smartLists() -> AsyncValueObservation<[SmartList]> {
    recordCall(methodName: "smartLists", parameters: ())
    return observatory.smartLists()
  }

  public func smartList(_ id: SmartList.ID) -> AsyncValueObservation<SmartList?> {
    recordCall(methodName: "smartList", parameters: id)
    return observatory.smartList(id)
  }

  public func smartListUnreadCounts() -> AsyncValueObservation<[SmartList.ID: Int]> {
    recordCall(methodName: "smartListUnreadCounts", parameters: ())
    return observatory.smartListUnreadCounts()
  }

  // MARK: - On Deck

  public func onDeck(_ episodeID: Episode.ID) -> AsyncValueObservation<OnDeck?> {
    recordCall(methodName: "onDeck", parameters: episodeID)
    return observatory.onDeck(episodeID)
  }

  // MARK: - Singular Observations

  public func podcastSeriesDetail(_ podcastID: Podcast.ID)
    -> SettledPlaybackObservation<PodcastSeriesDetail?>
  {
    recordCall(methodName: "podcastSeriesDetail", parameters: podcastID)
    var script = podcastSeriesDetailScript()
    if let next = script.first {
      script.removeFirst()
      podcastSeriesDetailScript(script)
      return SettledPlaybackObservation(observe: { next(podcastID) }, refreshes: { [] })
    }
    return observatory.podcastSeriesDetail(podcastID)
  }

  public func podcastEpisodeDetail(_ episodeID: Episode.ID)
    -> SettledPlaybackObservation<PodcastEpisodeDetailWithTags?>
  {
    recordCall(methodName: "podcastEpisodeDetail", parameters: episodeID)
    var script = podcastEpisodeDetailScript()
    if let next = script.first {
      script.removeFirst()
      podcastEpisodeDetailScript(script)
      return SettledPlaybackObservation(observe: { next(episodeID) }, refreshes: { [] })
    }
    return observatory.podcastEpisodeDetail(episodeID)
  }

  public func transcript(_ episodeID: Episode.ID) -> AsyncValueObservation<EpisodeTranscript?> {
    recordCall(methodName: "transcript", parameters: episodeID)
    return observatory.transcript(episodeID)
  }

  public func transcriptionCheckpoint(_ episodeID: Episode.ID)
    -> AsyncValueObservation<TranscriptionCheckpoint?>
  {
    recordCall(methodName: "transcriptionCheckpoint", parameters: episodeID)
    var script = transcriptionCheckpointScript()
    if let next = script.first {
      script.removeFirst()
      transcriptionCheckpointScript(script)
      return next(episodeID)
    }
    return observatory.transcriptionCheckpoint(episodeID)
  }

  // MARK: - Recommendations

  public func embeddedCandidateEpisodes(filter: SQLExpression) -> AsyncValueObservation<
    [CandidateEpisode]
  > {
    recordCall(methodName: "embeddedCandidateEpisodes", parameters: ())
    var script = embeddedCandidateEpisodesScript()
    if let next = script.first {
      script.removeFirst()
      embeddedCandidateEpisodesScript(script)
      return next()
    }
    return observatory.embeddedCandidateEpisodes(filter: filter)
  }

  public func scoringContextInputsWithoutPartialSignals(
    pipelineVersion: EmbeddingPipelineVersion
  ) -> AsyncValueObservation<ScoringContextInputs> {
    recordCall(
      methodName: "scoringContextInputsWithoutPartialSignals",
      parameters: pipelineVersion
    )
    var script = scoringContextInputsScript()
    if let next = script.first {
      script.removeFirst()
      scoringContextInputsScript(script)
      return next()
    }
    return observatory.scoringContextInputsWithoutPartialSignals(
      pipelineVersion: pipelineVersion
    )
  }

  public func embeddingWorkSignal() -> AsyncValueObservation<
    (
      latestEpisodeContentUpdate: Date?,
      latestPodcastContentUpdate: Date?
    )
  > {
    recordCall(methodName: "embeddingWorkSignal", parameters: ())
    var script = embeddingWorkSignalScript()
    if let next = script.first {
      script.removeFirst()
      embeddingWorkSignalScript(script)
      return next()
    }
    return observatory.embeddingWorkSignal()
  }
}
