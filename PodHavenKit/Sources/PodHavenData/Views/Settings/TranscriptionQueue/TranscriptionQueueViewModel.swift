// Copyright Justin Bishop, 2026

import FactoryKit
public import Foundation
import Logging
public import Observation
import PodHavenKit
import SwiftUI
public import Tagged

@Observable @MainActor public final class TranscriptionQueueViewModel {
  @ObservationIgnored @DynamicInjected(\.alert) private var alert
  @ObservationIgnored @DynamicInjected(\.repo) private var repo
  @ObservationIgnored @DynamicInjected(\.transcriptionProcessor) private var transcriptionProcessor
  @ObservationIgnored @DynamicInjected(\.transcriptionQueue) private var transcriptionQueue

  private static let log = Log.as(LogSubsystem.SettingsView.transcriptionQueue)

  public enum LoadingState: Equatable {
    case loading
    case loaded
    case failed
  }

  public struct Entry: Equatable, Identifiable {
    public let episode: PodcastEpisode
    public let progress: Double
    public let isActive: Bool

    public var id: Episode.ID { episode.id }

    package var percentage: Int {
      Int((progress * 100).rounded())
    }

    public var progressText: String {
      "\(percentage)%"
    }

    package init(episode: PodcastEpisode, progress: Double, isActive: Bool) {
      self.episode = episode
      self.progress = progress
      self.isActive = isActive
    }
  }

  private enum QueueMutation {
    struct Removal {
      let episodeIDs: [Episode.ID]
      let selectedEpisodeIDs: Set<Episode.ID>
    }

    case reorder([Episode.ID])
    case remove(Removal)
  }

  @ObservationIgnored private var mutationTask: Task<Void, Never>?
  @ObservationIgnored private var latestMutationID: UUID?
  @ObservationIgnored private var presentationRevision = UUID()
  private var temporarilyHiddenEpisodeIDs: Set<Episode.ID> = []

  public private(set) var loadingState: LoadingState = .loading
  private(set) var episodes: [PodcastEpisode] = []
  private(set) var checkpointProgress: [Episode.ID: Double] = [:]
  private(set) var liveProgress: [Episode.ID: Double] = [:]

  public var editMode: ListEditMode = .inactive {
    didSet {
      if !editMode.isEditing {
        selectedEpisodeIDs.removeAll()
      }
    }
  }

  public var selectedEpisodeIDs: Set<Episode.ID> = []

  private var projectedEntries: [Entry] {
    episodes.map { episode in
      let activeProgress = liveProgress[episode.id]
      return Entry(
        episode: episode,
        progress: activeProgress ?? checkpointProgress[episode.id] ?? 0,
        isActive: activeProgress != nil
      )
    }
  }

  public var entries: [Entry] {
    projectedEntries.filter { !temporarilyHiddenEpisodeIDs.contains($0.id) }
  }

  public var activeEntry: Entry? {
    projectedEntries.first(where: \.isActive)
  }

  public var waitingEntries: [Entry] {
    entries.filter { !$0.isActive }
  }

  private var projectedWaitingEntries: [Entry] {
    projectedEntries.filter { !$0.isActive }
  }

  public var allSelected: Bool {
    let waitingEpisodeIDs = Set(projectedWaitingEntries.map(\.id))
    return !waitingEpisodeIDs.isEmpty && selectedEpisodeIDs == waitingEpisodeIDs
  }

  public var canMoveSelectedToTop: Bool {
    let current = projectedWaitingEntries.map(\.id)
    guard !selectedEpisodeIDs.isEmpty else { return false }
    return current != orderedSelectionFirst(in: current)
  }

  public var canMoveSelectedToBottom: Bool {
    let current = projectedWaitingEntries.map(\.id)
    guard !selectedEpisodeIDs.isEmpty else { return false }
    return current != orderedSelectionLast(in: current)
  }

  public init() {}

  public func execute() async {
    await withDiscardingTaskGroup { group in
      group.addTask { [weak self] in
        guard let self else { return }
        await self.observeEpisodeIDs()
      }
      group.addTask { [weak self] in
        guard let self else { return }
        await self.observeLiveProgress()
      }
    }
  }

  public func retry() {
    loadingState = .loading
    let episodeIDs = transcriptionQueue.episodeIDs
    let revision = presentationRevision
    Task { [weak self] in
      guard let self else { return }
      await self.load(episodeIDs, presentationRevision: revision)
    }
  }

  public func selectAll() {
    selectedEpisodeIDs = Set(projectedWaitingEntries.map(\.id))
  }

  public func deselectAll() {
    selectedEpisodeIDs.removeAll()
  }

  public func setSelected(_ isSelected: Bool, episodeID: Episode.ID) {
    guard projectedWaitingEntries.contains(where: { $0.id == episodeID }) else { return }
    if isSelected {
      selectedEpisodeIDs.insert(episodeID)
    } else {
      selectedEpisodeIDs.remove(episodeID)
    }
  }

  public func move(fromOffsets: IndexSet, toOffset: Int) {
    guard temporarilyHiddenEpisodeIDs.isEmpty else { return }
    let displayedEpisodeIDs = episodes.map(\.id)
    guard
      latestMutationID != nil
        || transcriptionQueue.episodeIDs == displayedEpisodeIDs
    else {
      Self.log.notice(
        """
        Cannot drag stale transcription queue rows; \
        loadedEpisodes=\(displayedEpisodeIDs.count) \
        queuedEpisodes=\(transcriptionQueue.episodeIDs.count)
        """
      )
      return
    }
    var reordered = projectedWaitingEntries.map(\.id)
    reordered.move(fromOffsets: fromOffsets, toOffset: toOffset)
    applyWaitingOrder(reordered)
  }

  public func moveToTop(_ episodeID: Episode.ID) {
    let current = projectedWaitingEntries.map(\.id)
    guard let index = current.firstIndex(of: episodeID), index > current.startIndex else { return }
    var reordered = current
    let moved = reordered.remove(at: index)
    reordered.insert(moved, at: reordered.startIndex)
    applyWaitingOrder(reordered, temporarilyHiding: episodeID)
  }

  public func moveToBottom(_ episodeID: Episode.ID) {
    let current = projectedWaitingEntries.map(\.id)
    guard
      let index = current.firstIndex(of: episodeID),
      index < current.index(before: current.endIndex)
    else {
      return
    }
    var reordered = current
    let moved = reordered.remove(at: index)
    reordered.append(moved)
    applyWaitingOrder(reordered, temporarilyHiding: episodeID)
  }

  public func transcribeNow(_ episodeID: Episode.ID) {
    var reordered = projectedWaitingEntries.map(\.id)
    guard let index = reordered.firstIndex(of: episodeID) else { return }
    let moved = reordered.remove(at: index)
    reordered.insert(moved, at: reordered.startIndex)
    if let activeEntry {
      reordered.insert(activeEntry.id, at: reordered.index(after: reordered.startIndex))
    }
    applyOrder(reordered, temporarilyHiding: episodeID)
  }

  public func moveSelectedToTop() {
    applyWaitingOrder(orderedSelectionFirst(in: projectedWaitingEntries.map(\.id)))
  }

  public func moveSelectedToBottom() {
    applyWaitingOrder(orderedSelectionLast(in: projectedWaitingEntries.map(\.id)))
  }

  public func remove(_ episodeID: Episode.ID) {
    remove([episodeID])
  }

  public func removeSelected() {
    let removedEpisodeIDs = projectedWaitingEntries.map(\.id).filter(selectedEpisodeIDs.contains)
    remove(removedEpisodeIDs)
  }

  public func canMoveToTop(_ episodeID: Episode.ID) -> Bool {
    projectedWaitingEntries.first?.id != episodeID
  }

  public func canMoveToBottom(_ episodeID: Episode.ID) -> Bool {
    projectedWaitingEntries.last?.id != episodeID
  }

  public func canTranscribeNow(_ episodeID: Episode.ID) -> Bool {
    episodes.first?.id != episodeID
  }

  private func observeEpisodeIDs() async {
    for await episodeIDs in transcriptionQueue.$episodeIDs.stream() {
      guard !Task.isCancelled else { return }
      guard latestMutationID == nil else { continue }
      let revision = presentationRevision
      await reconcileEpisodes(episodeIDs, presentationRevision: revision)
    }
  }

  private func observeLiveProgress() async {
    var previousActiveEpisodeIDs = Set(transcriptionQueue.progress.keys)
    for await progress in transcriptionQueue.$progress.stream() {
      guard !Task.isCancelled else { return }
      let activeEpisodeIDs = Set(progress.keys)
      let pausedEpisodeIDs =
        previousActiveEpisodeIDs
        .subtracting(activeEpisodeIDs)
        .intersection(transcriptionQueue.episodeIDs)
      liveProgress = progress
      selectedEpisodeIDs.subtract(activeEpisodeIDs)
      previousActiveEpisodeIDs = activeEpisodeIDs

      guard !pausedEpisodeIDs.isEmpty else { continue }
      do {
        let refreshed = try await loadCheckpointProgress(for: Array(pausedEpisodeIDs))
        guard !Task.isCancelled else { return }
        for (episodeID, value) in refreshed
        where transcriptionQueue.episodeIDs.contains(episodeID) && liveProgress[episodeID] == nil {
          checkpointProgress[episodeID] = value
        }
      } catch {
        Self.log.caughtError(
          "Failed to refresh \(pausedEpisodeIDs.count) paused transcription checkpoints",
          error
        )
      }
    }
  }

  private func reconcileEpisodes(
    _ episodeIDs: [Episode.ID],
    presentationRevision revision: UUID
  ) async {
    guard
      latestMutationID == nil,
      presentationRevision == revision,
      transcriptionQueue.episodeIDs == episodeIDs
    else {
      return
    }
    if loadingState == .loaded {
      let loadedEpisodeIDs = episodes.map(\.id)
      if loadedEpisodeIDs == episodeIDs {
        return
      }

      let episodesByID = Dictionary(uniqueKeysWithValues: episodes.map { ($0.id, $0) })
      if episodesByID.count == episodeIDs.count,
        episodeIDs.allSatisfy({ episodesByID[$0] != nil })
      {
        episodes = episodeIDs.compactMap { episodesByID[$0] }
        selectedEpisodeIDs.formIntersection(Set(episodeIDs))
        return
      }
    }
    await load(episodeIDs, presentationRevision: revision)
  }

  private func load(
    _ episodeIDs: [Episode.ID],
    presentationRevision revision: UUID
  ) async {
    guard latestMutationID == nil, presentationRevision == revision else { return }
    guard transcriptionQueue.episodeIDs == episodeIDs else { return }
    do {
      async let loadedEpisodes = repo.podcastEpisodes(episodeIDs)
      async let loadedProgress = loadCheckpointProgress(for: episodeIDs)
      let (episodes, checkpointProgress) = try await (loadedEpisodes, loadedProgress)
      guard !Task.isCancelled else { return }
      guard latestMutationID == nil, presentationRevision == revision else { return }
      guard transcriptionQueue.episodeIDs == episodeIDs else { return }

      self.episodes = episodes
      self.checkpointProgress = checkpointProgress
      liveProgress = transcriptionQueue.progress
      selectedEpisodeIDs.formIntersection(Set(episodes.map(\.id)))
      loadingState = .loaded
    } catch {
      guard !Task.isCancelled else { return }
      guard latestMutationID == nil, presentationRevision == revision else { return }
      guard transcriptionQueue.episodeIDs == episodeIDs else { return }
      Self.log.caughtError(
        "Failed to load \(episodeIDs.count) transcription queue episodes",
        error
      )
      loadingState = .failed
    }
  }

  private func loadCheckpointProgress(
    for episodeIDs: [Episode.ID]
  ) async throws -> [Episode.ID: Double] {
    var loaded: [Episode.ID: Double] = [:]
    for episodeID in episodeIDs {
      try Task.checkCancellation()
      do {
        if let checkpoint = try await repo.transcriptionCheckpoint(episodeID) {
          loaded[episodeID] = checkpoint.progress
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        Self.log.caughtError(
          "Failed to load transcription checkpoint progress for episode \(episodeID)",
          error
        )
      }
    }
    return loaded
  }

  private func applyOrder(
    _ orderedEpisodeIDs: [Episode.ID],
    temporarilyHiding hiddenEpisodeID: Episode.ID? = nil
  ) {
    let current = episodes.map(\.id)
    guard current != orderedEpisodeIDs else { return }

    let episodesByID = Dictionary(uniqueKeysWithValues: episodes.map { ($0.id, $0) })
    guard
      episodesByID.count == orderedEpisodeIDs.count,
      orderedEpisodeIDs.allSatisfy({ episodesByID[$0] != nil })
    else {
      Self.log.notice("Cannot optimistically project a stale transcription queue reorder")
      return
    }
    if let hiddenEpisodeID {
      temporarilyHiddenEpisodeIDs.insert(hiddenEpisodeID)
    }
    episodes = orderedEpisodeIDs.compactMap { episodesByID[$0] }
    enqueueMutation(
      .reorder(orderedEpisodeIDs),
      temporarilyHiddenEpisodeID: hiddenEpisodeID
    )
  }

  private func applyWaitingOrder(
    _ orderedEpisodeIDs: [Episode.ID],
    temporarilyHiding hiddenEpisodeID: Episode.ID? = nil
  ) {
    guard
      let activeEntry,
      let activeIndex = episodes.firstIndex(where: { $0.id == activeEntry.id })
    else {
      applyOrder(orderedEpisodeIDs, temporarilyHiding: hiddenEpisodeID)
      return
    }
    var reordered = orderedEpisodeIDs
    reordered.insert(activeEntry.id, at: min(activeIndex, reordered.endIndex))
    applyOrder(reordered, temporarilyHiding: hiddenEpisodeID)
  }

  private func remove(_ episodeIDs: [Episode.ID]) {
    guard !episodeIDs.isEmpty else { return }
    let requestedEpisodeIDs = Set(episodeIDs)
    let removedEpisodeIDs = episodes.map(\.id).filter(requestedEpisodeIDs.contains)
    guard !removedEpisodeIDs.isEmpty else { return }

    let removedEpisodeIDSet = Set(removedEpisodeIDs)
    let removedSelectedEpisodeIDs = selectedEpisodeIDs.intersection(removedEpisodeIDSet)
    episodes.removeAll { removedEpisodeIDSet.contains($0.id) }
    selectedEpisodeIDs.subtract(removedEpisodeIDSet)
    enqueueMutation(
      .remove(
        QueueMutation.Removal(
          episodeIDs: removedEpisodeIDs,
          selectedEpisodeIDs: removedSelectedEpisodeIDs
        )
      )
    )
  }

  private func enqueueMutation(
    _ mutation: QueueMutation,
    temporarilyHiddenEpisodeID: Episode.ID? = nil
  ) {
    let previousTask = mutationTask
    let mutationID = UUID()
    latestMutationID = mutationID
    presentationRevision = mutationID
    mutationTask = Task { [self, previousTask] in
      if let previousTask {
        await previousTask.value
      }
      await self.performMutation(mutation)
      await self.finishMutation(
        mutationID,
        temporarilyHiddenEpisodeID: temporarilyHiddenEpisodeID
      )
    }
  }

  private func performMutation(_ mutation: QueueMutation) async {
    switch mutation {
    case .reorder(let orderedEpisodeIDs):
      do {
        guard try await transcriptionProcessor.reorder(orderedEpisodeIDs) else {
          Self.log.notice("Transcription processor rejected queue reorder")
          return
        }
      } catch {
        Self.log.caughtError("Failed to reorder transcription queue", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    case .remove(let removal):
      await performRemoval(removal)
    }
  }

  private func performRemoval(_ removal: QueueMutation.Removal) async {
    var firstRemarkableError: (any Error)?
    for episodeID in removal.episodeIDs {
      do {
        try await transcriptionProcessor.pause(episodeID)
      } catch {
        if removal.selectedEpisodeIDs.contains(episodeID) {
          selectedEpisodeIDs.insert(episodeID)
        }
        Self.log.caughtError(
          "Failed to remove transcription \(episodeID) from the queue",
          error
        )
        if firstRemarkableError == nil, ErrorKit.isRemarkable(error) {
          firstRemarkableError = error
        }
      }
    }
    if let firstRemarkableError {
      alert(ErrorKit.message(for: firstRemarkableError))
    }
  }

  private func finishMutation(
    _ mutationID: UUID,
    temporarilyHiddenEpisodeID: Episode.ID?
  ) async {
    guard latestMutationID == mutationID else {
      if let temporarilyHiddenEpisodeID {
        temporarilyHiddenEpisodeIDs.remove(temporarilyHiddenEpisodeID)
      }
      return
    }
    latestMutationID = nil
    mutationTask = nil
    await reconcileEpisodes(
      transcriptionQueue.episodeIDs,
      presentationRevision: presentationRevision
    )
    if let temporarilyHiddenEpisodeID {
      temporarilyHiddenEpisodeIDs.remove(temporarilyHiddenEpisodeID)
    }
  }

  private func orderedSelectionFirst(in episodeIDs: [Episode.ID]) -> [Episode.ID] {
    episodeIDs.filter(selectedEpisodeIDs.contains)
      + episodeIDs.filter { !selectedEpisodeIDs.contains($0) }
  }

  private func orderedSelectionLast(in episodeIDs: [Episode.ID]) -> [Episode.ID] {
    episodeIDs.filter { !selectedEpisodeIDs.contains($0) }
      + episodeIDs.filter(selectedEpisodeIDs.contains)
  }
}
