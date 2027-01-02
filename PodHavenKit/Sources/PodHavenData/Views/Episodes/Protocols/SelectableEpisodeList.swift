// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
public import IdentifiedCollections
import Logging
import OrderedCollections
import PodHavenKit
public import Tagged

@MainActor public protocol SelectableEpisodeList: SelectableList, AnyObject
where Item == EpisodeType {
  associatedtype EpisodeType: EpisodeListable & Searchable

  var episodeList: PowerList<EpisodeType> { get }

  var selectedEpisodes: [EpisodeType] { get }
  var selectedSavedEpisodeIDs: [Episode.ID] { get }

  // Must Implement: Saves new PodcastEpisodes as needed while preserving the
  // source row for every successfully resolved episode.
  func resolvedPodcastEpisodes(for episodes: [EpisodeType]) async throws
    -> [ResolvedPodcastEpisode<EpisodeType>]

  var anySelectedQueued: Bool { get }
  var anySelectedNotAtTopOfQueue: Bool { get }
  var anySelectedNotAtBottomOfQueue: Bool { get }
  var anySelectedNotQueued: Bool { get }
  var anySelectedNotCached: Bool { get }
  var anySelectedNotSavedInCache: Bool { get }
  var anySelectedSavedInCache: Bool { get }
  var anySelectedCanClearCache: Bool { get }
  var anySelectedCanStopCaching: Bool { get }
  var anySelectedUnfinished: Bool { get }
  var anySelectedRated: Bool { get }

  func addSelectedEpisodesToTopOfQueue()
  func addSelectedEpisodesToBottomOfQueue()
  func replaceQueueWithSelected()
  func dequeueSelectedEpisodes()
  func cacheSelectedEpisodes()
  func uncacheSelectedEpisodes()
  func unsaveSelectedEpisodesFromCache()
  func cancelSelectedEpisodeDownloads()
  func markSelectedEpisodesFinished()
  func transcribeSelectedEpisodes()
  func rateSelectedEpisodes(rating: EpisodeRating?)
  func applyTagToSelectedEpisodes(_ tagID: Tag.ID)
  func removeTagFromSelectedEpisodes(_ tagID: Tag.ID)

  // Fired after a consuming bulk action mutates `episodes` successfully. Default
  // no-op; discovery overrides it to drop the acted-on picks, mirroring the
  // per-row `didPerformAction` hook.
  func didPerformBulkAction(on episodes: [EpisodeType])
}

extension SelectableEpisodeList {
  private var cacheManager: CacheManager { Container.shared.cacheManager() }
  private var queue: any Queueing { Container.shared.queue() }
  private var repo: any Databasing { Container.shared.repo() }
  private var sharedState: SharedState { Container.shared.sharedState() }
  private var transcriptionProcessor: TranscriptionProcessor {
    Container.shared.transcriptionProcessor()
  }
  private var transcriptionQueue: TranscriptionQueue { Container.shared.transcriptionQueue() }
  private var alert: Alert { Container.shared.alert() }

  nonisolated private static var log: Logger { Log.as(LogSubsystem.ViewProtocols.episodeList) }

  // MARK: - SelectableList

  public var isSelecting: Bool { episodeList.isSelecting }
  public func setSelecting(_ value: Bool) { episodeList.setSelecting(value) }
  public var isSelected: BindableDictionary<EpisodeType.ID, Bool> { episodeList.isSelected }
  public var anySelected: Bool { episodeList.anySelected }
  public var anyNotSelected: Bool { episodeList.anyNotSelected }
  public var selectedEntries: IdentifiedArrayOf<EpisodeType> { episodeList.selectedEntries }
  public var selectedEntryIDs: [EpisodeType.ID] { selectedEntries.ids.elements }
  public func selectAllEntries() { episodeList.selectAllEntries() }
  public func unselectAllEntries() { episodeList.unselectAllEntries() }

  // MARK: - Selection Getters

  public var selectedEpisodes: [EpisodeType] { selectedEntries.elements }
  public var selectedSavedEpisodeIDs: [Episode.ID] {
    selectedEpisodes.compactMap(\.episodeID)
  }

  // Resolves the selection captured when an action was requested; the live
  // selection may have changed by the time the action's Task runs.
  private func resolvedPodcastEpisodeIDs(for episodes: [EpisodeType]) async throws
    -> [Episode.ID]
  {
    try await resolvedPodcastEpisodes(for: episodes).map(\.podcastEpisode.id)
  }

  // MARK: - "Any"? Getters

  public var anySelectedQueued: Bool {
    selectedEpisodes.contains { $0.queued }
  }

  public var anySelectedNotQueued: Bool {
    selectedEpisodes.contains { !$0.queued }
  }

  public var anySelectedNotAtTopOfQueue: Bool {
    selectedEpisodes.contains { !($0.queueOrder == 0) }
  }

  public var anySelectedNotAtBottomOfQueue: Bool {
    selectedEpisodes.contains { $0.queueOrder != sharedState.maxQueuePosition }
  }

  public var anySelectedNotCached: Bool {
    selectedEpisodes.contains { $0.cacheStatus != .cached }
  }

  public var anySelectedNotSavedInCache: Bool {
    selectedEpisodes.contains { $0.cacheStatus != .cached && !$0.saveInCache }
  }

  public var anySelectedSavedInCache: Bool {
    selectedEpisodes.contains { $0.saveInCache }
  }

  public var anySelectedCanClearCache: Bool {
    selectedEpisodes.contains { $0.cacheStatus == .cached && CacheManager.canClearCache($0) }
  }

  public var anySelectedCanStopCaching: Bool {
    selectedEpisodes.contains { $0.cacheStatus == .caching && CacheManager.canClearCache($0) }
  }

  public var anySelectedUnfinished: Bool {
    selectedEpisodes.contains { !$0.finished }
  }

  public var anySelectedRated: Bool {
    selectedEpisodes.contains { $0.rating != nil }
  }

  // MARK: - Post-Action Hook

  public func didPerformBulkAction(on episodes: [EpisodeType]) {}

  // MARK: - Actions

  public func addSelectedEpisodesToBottomOfQueue() {
    let episodes = selectedEpisodes
    guard !episodes.isEmpty else {
      Self.log.notice("addSelectedEpisodesToBottomOfQueue: requested with no episodes selected")
      return
    }

    Self.log.debug("addSelectedEpisodesToBottomOfQueue: queueing \(episodes.count) episodes")

    Task { [weak self] in
      guard let self else { return }

      do {
        let episodeIDs = try await resolvedPodcastEpisodeIDs(for: episodes)
        try await queue.append(episodeIDs)
        didPerformBulkAction(on: episodes)
      } catch {
        Self.log.caughtError("addSelectedEpisodesToBottomOfQueue: failed", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func addSelectedEpisodesToTopOfQueue() {
    let episodes = selectedEpisodes
    guard !episodes.isEmpty else {
      Self.log.notice("addSelectedEpisodesToTopOfQueue: requested with no episodes selected")
      return
    }

    Self.log.debug("addSelectedEpisodesToTopOfQueue: queueing \(episodes.count) episodes")

    Task { [weak self] in
      guard let self else { return }

      do {
        let episodeIDs = try await resolvedPodcastEpisodeIDs(for: episodes)
        try await queue.unshift(episodeIDs)
        didPerformBulkAction(on: episodes)
      } catch {
        Self.log.caughtError("addSelectedEpisodesToTopOfQueue: failed", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func replaceQueueWithSelected() {
    let episodes = selectedEpisodes
    guard !episodes.isEmpty else {
      Self.log.notice("replaceQueueWithSelected: requested with no episodes selected")
      return
    }

    Self.log.debug("replaceQueueWithSelected: replacing queue with \(episodes.count) episodes")

    Task { [weak self] in
      guard let self else { return }

      do {
        let episodeIDs = try await resolvedPodcastEpisodeIDs(for: episodes)
        try await queue.replace(episodeIDs)
        didPerformBulkAction(on: episodes)
      } catch {
        Self.log.caughtError("replaceQueueWithSelected: failed", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func dequeueSelectedEpisodes() {
    let episodes = selectedEpisodes
    let queuedSavedEpisodeIDs = episodes.filter(\.queued).compactMap(\.episodeID)
    guard !queuedSavedEpisodeIDs.isEmpty else {
      Self.log.notice(
        "dequeueSelectedEpisodes: no queued episodes among \(episodes.count) selected"
      )
      return
    }

    Self.log.debug(
      "dequeueSelectedEpisodes: dequeueing \(queuedSavedEpisodeIDs.count) of \(episodes.count) selected episodes"
    )

    Task { [weak self] in
      guard let self else { return }

      do {
        try await queue.dequeue(queuedSavedEpisodeIDs)
      } catch {
        Self.log.caughtError(
          "dequeueSelectedEpisodes: failed to dequeue \(queuedSavedEpisodeIDs.count) episodes",
          error
        )
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func cacheSelectedEpisodes() {
    let episodes = selectedEpisodes
    guard anySelectedNotCached else {
      Self.log.notice(
        "cacheSelectedEpisodes: no uncached episodes among \(episodes.count) selected"
      )
      return
    }

    Self.log.debug("cacheSelectedEpisodes: caching \(episodes.count) selected episodes")

    Task { [weak self] in
      guard let self else { return }

      let episodeIDs: [Episode.ID]
      do {
        episodeIDs = try await resolvedPodcastEpisodeIDs(for: episodes)
      } catch {
        Self.log.caughtError("cacheSelectedEpisodes: failed to resolve episode IDs", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
        return
      }

      let failure = await Self.firstRemarkableFailure(
        forEach: episodeIDs,
        logging: "cacheSelectedEpisodes: failed for episode"
      ) { episodeID in
        try await Container.shared.cacheManager().downloadToCache(for: episodeID)
      }
      guard let failure else { return }
      alert(ErrorKit.message(for: failure))
    }
  }

  public func uncacheSelectedEpisodes() {
    let selectedCount = selectedEpisodes.count
    let cachedEpisodeIDs =
      selectedEpisodes
      .filter { $0.episodeID != nil && $0.cacheStatus == .cached }
      .compactMap(\.episodeID)
    guard !cachedEpisodeIDs.isEmpty else {
      Self.log.notice("uncacheSelectedEpisodes: no cached episodes among \(selectedCount) selected")
      return
    }

    Self.log.debug(
      "uncacheSelectedEpisodes: uncaching \(cachedEpisodeIDs.count) of \(selectedCount) selected episodes"
    )

    let log = Self.log
    let alert = self.alert
    Task {
      do {
        try await Container.shared.repo().updateSaveInCache(cachedEpisodeIDs, saveInCache: false)
      } catch {
        log.caughtError(
          "uncacheSelectedEpisodes: failed to unsave \(cachedEpisodeIDs.count) episodes",
          error
        )
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
        return
      }

      let failure = await Self.firstRemarkableFailure(
        forEach: cachedEpisodeIDs,
        logging: "uncacheSelectedEpisodes: failed to clear cache for episode"
      ) { episodeID in
        try await Container.shared.cacheManager().clearCache(for: episodeID)
      }
      guard let failure else { return }
      alert(ErrorKit.message(for: failure))
    }
  }

  public func saveSelectedEpisodesInCache() {
    let episodes = selectedEpisodes
    guard anySelectedNotSavedInCache else {
      Self.log.notice(
        "saveSelectedEpisodesInCache: no unsaved episodes among \(episodes.count) selected"
      )
      return
    }

    Self.log.debug("saveSelectedEpisodesInCache: saving \(episodes.count) selected episodes")

    let log = Self.log
    Task { [weak self] in
      guard let self else { return }

      let episodeIDs: [Episode.ID]
      do {
        episodeIDs = try await resolvedPodcastEpisodeIDs(for: episodes)
      } catch {
        log.caughtError("saveSelectedEpisodesInCache: failed to resolve episode IDs", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
        return
      }

      do {
        try await Container.shared.repo().updateSaveInCache(episodeIDs, saveInCache: true)
      } catch {
        log.caughtError(
          "saveSelectedEpisodesInCache: failed to save \(episodeIDs.count) episodes",
          error
        )
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
        return
      }

      let failure = await Self.firstRemarkableFailure(
        forEach: episodeIDs,
        logging: "saveSelectedEpisodesInCache: failed to cache episode"
      ) { episodeID in
        try await Container.shared.cacheManager().downloadToCache(for: episodeID)
      }
      guard let failure else { return }
      alert(ErrorKit.message(for: failure))
    }
  }

  public func unsaveSelectedEpisodesFromCache() {
    let selectedCount = selectedEpisodes.count
    let savedEpisodeIDs =
      selectedEpisodes
      .filter { $0.episodeID != nil && $0.saveInCache }
      .compactMap(\.episodeID)
    guard !savedEpisodeIDs.isEmpty else {
      Self.log.notice(
        "unsaveSelectedEpisodesFromCache: no saved episodes among \(selectedCount) selected"
      )
      return
    }

    Self.log.debug(
      "unsaveSelectedEpisodesFromCache: unsaving \(savedEpisodeIDs.count) of \(selectedCount) selected episodes"
    )

    let log = Self.log
    let alert = self.alert
    Task {
      do {
        try await Container.shared.repo().updateSaveInCache(savedEpisodeIDs, saveInCache: false)
      } catch {
        log.caughtError(
          "unsaveSelectedEpisodesFromCache: failed to unsave \(savedEpisodeIDs.count) episodes",
          error
        )
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func cancelSelectedEpisodeDownloads() {
    let selectedCount = selectedEpisodes.count
    let downloadingEpisodeIDs =
      selectedEpisodes
      .filter { $0.episodeID != nil && $0.cacheStatus == .caching }
      .compactMap(\.episodeID)
    guard !downloadingEpisodeIDs.isEmpty else {
      Self.log.notice(
        "cancelSelectedEpisodeDownloads: no downloading episodes among \(selectedCount) selected"
      )
      return
    }

    Self.log.debug(
      "cancelSelectedEpisodeDownloads: cancelling \(downloadingEpisodeIDs.count) of \(selectedCount) selected episodes"
    )

    let alert = self.alert
    Task {
      let failure = await Self.firstRemarkableFailure(
        forEach: downloadingEpisodeIDs,
        logging: "cancelSelectedEpisodeDownloads: failed for episode"
      ) { episodeID in
        try await Container.shared.cacheManager().clearCache(for: episodeID)
      }
      guard let failure else { return }
      alert(ErrorKit.message(for: failure))
    }
  }

  public func markSelectedEpisodesFinished() {
    let episodes = selectedEpisodes
    guard anySelectedUnfinished else {
      Self.log.notice(
        "markSelectedEpisodesFinished: no unfinished episodes among \(episodes.count) selected"
      )
      return
    }

    Self.log.debug("markSelectedEpisodesFinished: marking \(episodes.count) episodes finished")

    Task { [weak self] in
      guard let self else { return }

      do {
        let episodeIDs = try await resolvedPodcastEpisodeIDs(for: episodes)
        try await repo.markFinished(episodeIDs)
        didPerformBulkAction(on: episodes)
      } catch {
        Self.log.caughtError("markSelectedEpisodesFinished: failed", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func rateSelectedEpisodes(rating: EpisodeRating?) {
    let episodes = selectedEpisodes
    guard !episodes.isEmpty else {
      Self.log.notice("rateSelectedEpisodes: requested with no episodes selected")
      return
    }

    Self.log.debug(
      "rateSelectedEpisodes: rating \(episodes.count) episodes: \(String(describing: rating))"
    )

    Task { [weak self] in
      guard let self else { return }

      do {
        let episodeIDs = try await resolvedPodcastEpisodeIDs(for: episodes)
        try await repo.updateRating(episodeIDs, rating: rating)
        didPerformBulkAction(on: episodes)
      } catch {
        Self.log.caughtError(
          "rateSelectedEpisodes: failed for \(episodes.count) episodes",
          error
        )
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func applyTagToSelectedEpisodes(_ tagID: Tag.ID) {
    let episodeIDs = selectedSavedEpisodeIDs
    guard !episodeIDs.isEmpty else {
      Self.log.notice("applyTagToSelectedEpisodes: no saved episodes selected for tag \(tagID)")
      return
    }

    Self.log.debug(
      "applyTagToSelectedEpisodes: tagging \(episodeIDs.count) episodes with tag \(tagID)"
    )

    let log = Self.log
    let alert = self.alert
    Task {
      do {
        try await Container.shared.repo().addTag(tagID, toEpisodes: episodeIDs)
      } catch {
        log.caughtError(
          "applyTagToSelectedEpisodes: failed for \(episodeIDs.count) episodes, tag \(tagID)",
          error
        )
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func removeTagFromSelectedEpisodes(_ tagID: Tag.ID) {
    let episodeIDs = selectedSavedEpisodeIDs
    guard !episodeIDs.isEmpty else {
      Self.log.notice("removeTagFromSelectedEpisodes: no saved episodes selected for tag \(tagID)")
      return
    }

    Self.log.debug(
      "removeTagFromSelectedEpisodes: untagging \(episodeIDs.count) episodes from tag \(tagID)"
    )

    let log = Self.log
    let alert = self.alert
    Task {
      do {
        _ = try await Container.shared.repo().removeTag(tagID, fromEpisodes: episodeIDs)
      } catch {
        log.caughtError(
          "removeTagFromSelectedEpisodes: failed for \(episodeIDs.count) episodes, tag \(tagID)",
          error
        )
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  // MARK: - Helpers

  // Logs each failure and returns the first remarkable one so the caller alerts
  // once for the whole selection.
  nonisolated private static func firstRemarkableFailure(
    forEach episodeIDs: [Episode.ID],
    logging header: String,
    _ operation: @escaping @Sendable (Episode.ID) async throws -> Void
  ) async -> (any Error)? {
    let log = Self.log
    return await withTaskGroup(of: (any Error)?.self) { group in
      for episodeID in episodeIDs {
        group.addTask {
          do {
            try await operation(episodeID)
            return nil
          } catch {
            log.caughtError("\(header) \(episodeID)", error)
            return error
          }
        }
      }

      var firstRemarkable: (any Error)?
      for await error in group {
        guard firstRemarkable == nil, let error, ErrorKit.isRemarkable(error) else { continue }
        firstRemarkable = error
      }
      return firstRemarkable
    }
  }
}

// MARK: - Tag Selection Helpers

extension SelectableEpisodeList where Self: ManagingEpisodes {
  public var anySelectedCanTranscribe: Bool {
    selectedEpisodes.contains { canTranscribe($0) }
  }

  public func transcribeSelectedEpisodes() {
    let episodes = selectedEpisodes.filter { canTranscribe($0) }
    guard !episodes.isEmpty else {
      Self.log.notice("transcribeSelectedEpisodes: no eligible episodes selected")
      return
    }
    Self.log.debug("transcribeSelectedEpisodes: resolving \(episodes.count) episodes")

    Task { [weak self] in
      guard let self else { return }

      let resolvedEpisodes: [ResolvedPodcastEpisode<EpisodeType>]
      do {
        resolvedEpisodes = try await resolvedPodcastEpisodes(for: episodes)
      } catch {
        Self.log.caughtError("transcribeSelectedEpisodes: failed", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
        return
      }
      guard !resolvedEpisodes.isEmpty else {
        Self.log.notice("transcribeSelectedEpisodes: no selected episodes resolved")
        return
      }

      let eligibleEpisodes = resolvedEpisodes.filter {
        canTranscribeResolvedEpisode($0.podcastEpisode)
      }
      guard !eligibleEpisodes.isEmpty else {
        Self.log.notice("transcribeSelectedEpisodes: no resolved episodes remain eligible")
        return
      }

      do {
        try await transcriptionProcessor.enqueue(
          eligibleEpisodes.map(\.podcastEpisode.id)
        )
      } catch let error as TranscriptionQueueError {
        Self.log.caughtError(
          "transcribeSelectedEpisodes: rejected \(eligibleEpisodes.count) episodes",
          error,
          level: .notice
        )
        alert(
          title: error.alertTitle,
          ErrorKit.message(for: error)
        )
        return
      } catch {
        Self.log.caughtError(
          "transcribeSelectedEpisodes: failed to enqueue \(eligibleEpisodes.count) episodes",
          error
        )
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
        return
      }
      didPerformBulkAction(on: eligibleEpisodes.map(\.source))
    }
  }

  // True only when every selected episode has loaded tag data.
  public var selectionHasTagData: Bool {
    !selectedEpisodes.isEmpty && selectedEpisodes.allSatisfy { tagIDs(for: $0) != nil }
  }

  public var selectedEpisodesTagUnion: Set<Tag.ID> {
    selectedEpisodes.reduce(into: Set<Tag.ID>()) { union, episode in
      if let tagIDs = tagIDs(for: episode) {
        union.formUnion(tagIDs)
      }
    }
  }

  public var selectedEpisodesTagIntersection: Set<Tag.ID> {
    var intersection: Set<Tag.ID>?
    for episode in selectedEpisodes {
      guard let tagIDs = tagIDs(for: episode) else { continue }
      if let current = intersection {
        let next = current.intersection(tagIDs)
        if next.isEmpty { return [] }
        intersection = next
      } else {
        intersection = tagIDs
      }
    }
    return intersection ?? []
  }
}

extension SelectableEpisodeList where EpisodeType == PodcastEpisode {
  public func resolvedPodcastEpisodes(for episodes: [PodcastEpisode]) async throws
    -> [ResolvedPodcastEpisode<PodcastEpisode>]
  {
    episodes.map { ResolvedPodcastEpisode(source: $0, podcastEpisode: $0) }
  }
}

extension SelectableEpisodeList where EpisodeType == ListablePodcastEpisode {
  public func resolvedPodcastEpisodes(for episodes: [ListablePodcastEpisode]) async throws
    -> [ResolvedPodcastEpisode<ListablePodcastEpisode>]
  {
    let podcastEpisodes = try await Container.shared.repo()
      .podcastEpisodes(
        episodes.compactMap(\.episodeID)
      )
    let podcastEpisodesByID = Dictionary(
      uniqueKeysWithValues: podcastEpisodes.map { ($0.id, $0) }
    )
    return episodes.compactMap { episode in
      guard let episodeID = episode.episodeID,
        let podcastEpisode = podcastEpisodesByID[episodeID]
      else { return nil }
      return ResolvedPodcastEpisode(source: episode, podcastEpisode: podcastEpisode)
    }
  }
}
