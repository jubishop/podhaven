// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import Logging
import PodHavenKit
public import Tagged

@MainActor public protocol ManagingEpisodes: AnyObject {
  associatedtype EpisodeType: EpisodeListable

  func isEpisodePlaying(_ episode: EpisodeType) -> Bool
  func isEpisodeAtBottomOfQueue(_ episode: EpisodeType) -> Bool
  func canClearCache(_ episode: EpisodeType) -> Bool

  func playEpisode(_ episode: EpisodeType)
  func pauseEpisode(_ episode: EpisodeType)
  func queueEpisodeOnTop(_ episode: EpisodeType, swipeAction: Bool)
  func queueEpisodeAtBottom(_ episode: EpisodeType, swipeAction: Bool)
  func removeEpisodeFromQueue(_ episode: EpisodeType)
  func cacheEpisode(_ episode: EpisodeType)
  func uncacheEpisode(_ episode: EpisodeType)
  func saveEpisodeInCache(_ episode: EpisodeType)
  func unsaveEpisodeFromCache(_ episode: EpisodeType)
  func rateEpisode(_ episode: EpisodeType, rating: EpisodeRating?)
  func markEpisodeFinished(_ episode: EpisodeType)
  func transcribeEpisode(_ episode: EpisodeType)
  func addTag(_ tagID: Tag.ID, to episode: EpisodeType)
  func removeTag(_ tagID: Tag.ID, from episode: EpisodeType)

  // Tags currently assigned to `episode`, or `nil` when this view model has
  // no tag UI for it (e.g. unsaved/preview episodes).
  func tagIDs(for episode: EpisodeType) -> Set<Tag.ID>?

  // Hook fired after a row-action mutation lands successfully. Default no-op;
  // conformers override when they need post-action bookkeeping.
  func didPerformAction(_ episode: EpisodeType)

  func getOrCreatePodcastEpisode(_ episode: EpisodeType) async throws -> PodcastEpisode
}

extension ManagingEpisodes {
  private var cacheManager: CacheManager { Container.shared.cacheManager() }
  private var playManager: PlayManager { Container.shared.playManager() }
  private var queue: any Queueing { Container.shared.queue() }
  private var repo: any Databasing { Container.shared.repo() }
  private var sharedState: SharedState { Container.shared.sharedState() }
  private var transcriptionAvailability: TranscriptionAvailability {
    Container.shared.transcriptionAvailability()
  }
  private var transcriptionProcessor: TranscriptionProcessor {
    Container.shared.transcriptionProcessor()
  }
  private var transcriptionQueue: TranscriptionQueue { Container.shared.transcriptionQueue() }

  private var alert: Alert { Container.shared.alert() }

  nonisolated private static var log: Logger { Log.as(LogSubsystem.ViewProtocols.managingEpisode) }

  // MARK: - Getters

  public func isEpisodePlaying(_ episode: EpisodeType) -> Bool {
    sharedState.isEpisodePlaying(episode)
  }

  public func isEpisodeAtBottomOfQueue(_ episode: EpisodeType) -> Bool {
    guard let queueOrder = episode.queueOrder,
      let maxQueuePosition = sharedState.maxQueuePosition
    else { return false }
    return queueOrder == maxQueuePosition
  }

  public func canClearCache(_ episode: EpisodeType) -> Bool {
    episode.cacheStatus != .uncached && CacheManager.canClearCache(episode)
  }

  public func canTranscribe(_ episode: EpisodeType) -> Bool {
    guard transcriptionAvailability.isAvailable else { return false }
    guard !episode.hasTranscript else { return false }
    guard let episodeID = episode.episodeID else { return !episode.hasTranscript }
    return
      transcriptionQueue
      .status(for: episodeID, hasTranscript: episode.hasTranscript)
      .canTranscribe
  }

  func canTranscribeResolvedEpisode(_ episode: PodcastEpisode) -> Bool {
    guard transcriptionAvailability.isAvailable else { return false }
    guard !episode.hasTranscript else { return false }
    return
      transcriptionQueue
      .status(for: episode.id, hasTranscript: episode.hasTranscript)
      .canTranscribe
  }

  // MARK: - Actions

  public func playEpisode(_ episode: EpisodeType) {
    Task { [weak self] in
      guard let self else { return }

      do {
        let podcastEpisode = try await getOrCreatePodcastEpisode(episode)
        try await playManager.play(podcastEpisode)
        didPerformAction(episode)
      } catch {
        Self.log.caughtError("playEpisode: failed for \(episode.title)", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func pauseEpisode(_ episode: EpisodeType) {
    guard isEpisodePlaying(episode) else { return }

    Task { [weak self] in
      guard let self else { return }

      await playManager.pause()
    }
  }

  public func queueEpisodeOnTop(_ episode: EpisodeType, swipeAction: Bool = false) {
    guard episode.queueOrder != 0 else { return }

    Task { [weak self] in
      guard let self else { return }

      do {
        let episodeID = try await getOrCreateEpisodeID(episode)
        try await queue.unshift(episodeID)
        didPerformAction(episode)
      } catch {
        Self.log.caughtError("queueEpisodeOnTop: failed for \(episode.title)", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func queueEpisodeAtBottom(_ episode: EpisodeType, swipeAction: Bool = false) {
    guard !isEpisodeAtBottomOfQueue(episode) else { return }

    Task { [weak self] in
      guard let self else { return }

      do {
        let episodeID = try await getOrCreateEpisodeID(episode)
        try await queue.append(episodeID)
        didPerformAction(episode)
      } catch {
        Self.log.caughtError("queueEpisodeAtBottom: failed for \(episode.title)", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func removeEpisodeFromQueue(_ episode: EpisodeType) {
    guard episode.queued else { return }

    Task { [weak self] in
      guard let self else { return }

      do {
        let episodeID = try await getOrCreateEpisodeID(episode)
        try await queue.dequeue(episodeID)
      } catch {
        Self.log.caughtError("removeEpisodeFromQueue: failed for \(episode.title)", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func cacheEpisode(_ episode: EpisodeType) {
    Task { [weak self] in
      guard let self else { return }

      do {
        let episodeID = try await getOrCreateEpisodeID(episode)
        try await cacheManager.downloadToCache(for: episodeID)
      } catch {
        Self.log.caughtError("cacheEpisode: failed for \(episode.title)", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func uncacheEpisode(_ episode: EpisodeType) {
    guard canClearCache(episode) else { return }

    Task { [weak self] in
      guard let self else { return }

      let episodeID: Episode.ID
      do {
        episodeID = try await getOrCreateEpisodeID(episode)
      } catch {
        Self.log.caughtError("uncacheEpisode: failed to get/create episode \(episode.title)", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
        return
      }

      do {
        try await repo.updateSaveInCache(episodeID, saveInCache: false)
      } catch {
        Self.log.caughtError("uncacheEpisode: failed to unsave episode \(episode.title)", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
        return
      }

      do {
        try await cacheManager.clearCache(for: episodeID)
      } catch {
        Self.log.caughtError("uncacheEpisode: failed to clear cache for \(episode.title)", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func saveEpisodeInCache(_ episode: EpisodeType) {
    Task { [weak self] in
      guard let self else { return }

      let episodeID: Episode.ID
      do {
        episodeID = try await getOrCreateEpisodeID(episode)
      } catch {
        Self.log.caughtError(
          "saveEpisodeInCache: failed to get/create episode \(episode.title)",
          error
        )
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
        return
      }

      do {
        try await repo.updateSaveInCache(episodeID, saveInCache: true)
      } catch {
        Self.log.caughtError("saveEpisodeInCache: failed to save episode \(episode.title)", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
        return
      }

      do {
        try await cacheManager.downloadToCache(for: episodeID)
      } catch {
        Self.log.caughtError("saveEpisodeInCache: failed to cache episode \(episode.title)", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func unsaveEpisodeFromCache(_ episode: EpisodeType) {
    guard episode.saveInCache else { return }

    Task { [weak self] in
      guard let self else { return }

      do {
        let episodeID = try await getOrCreateEpisodeID(episode)
        try await repo.updateSaveInCache(episodeID, saveInCache: false)
      } catch {
        Self.log.caughtError("unsaveEpisodeFromCache: failed for \(episode.title)", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func markEpisodeFinished(_ episode: EpisodeType) {
    guard !episode.finished else { return }

    Task { [weak self] in
      guard let self else { return }

      do {
        let episodeID = try await getOrCreateEpisodeID(episode)
        try await repo.markFinished(episodeID)
        didPerformAction(episode)
      } catch {
        Self.log.caughtError("markEpisodeFinished: failed for \(episode.title)", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func transcribeEpisode(_ episode: EpisodeType) {
    guard canTranscribe(episode) else { return }

    Task { [weak self] in
      guard let self else { return }

      do {
        let podcastEpisode = try await getOrCreatePodcastEpisode(episode)
        guard canTranscribeResolvedEpisode(podcastEpisode) else { return }
        try await transcriptionProcessor.enqueue(podcastEpisode.id)
        didPerformAction(episode)
      } catch let error as TranscriptionQueueError {
        Self.log.caughtError(
          "transcribeEpisode: rejected for \(episode.title)",
          error,
          level: .notice
        )
        alert(
          title: error.alertTitle,
          ErrorKit.message(for: error)
        )
      } catch {
        Self.log.caughtError("transcribeEpisode: failed for \(episode.title)", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func rateEpisode(_ episode: EpisodeType, rating: EpisodeRating?) {
    guard episode.rating != rating else { return }

    Task { [weak self] in
      guard let self else { return }

      do {
        let episodeID = try await getOrCreateEpisodeID(episode)
        try await repo.updateRating(episodeID, rating: rating)
        didPerformAction(episode)
      } catch {
        Self.log.caughtError("rateEpisode: failed for \(episode.title)", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func addTag(_ tagID: Tag.ID, to episode: EpisodeType) {
    Task { [weak self] in
      guard let self else { return }

      do {
        let episodeID = try await getOrCreateEpisodeID(episode)
        try await repo.addTag(tagID, to: episodeID)
      } catch {
        Self.log.caughtError(
          "addTag: failed to add tag \(tagID) to episode \(episode.title)",
          error
        )
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func removeTag(_ tagID: Tag.ID, from episode: EpisodeType) {
    Task { [weak self] in
      guard let self else { return }

      do {
        let episodeID = try await getOrCreateEpisodeID(episode)
        _ = try await repo.removeTag(tagID, from: episodeID)
      } catch {
        Self.log.caughtError(
          "removeTag: failed to remove tag \(tagID) from episode \(episode.title)",
          error
        )
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  public func tagIDs(for episode: EpisodeType) -> Set<Tag.ID>? { nil }

  public func didPerformAction(_ episode: EpisodeType) {}

  // MARK: - Helpers

  private func getOrCreateEpisodeID(_ episode: EpisodeType) async throws -> Episode.ID {
    try await getOrCreatePodcastEpisode(episode).id
  }
}

extension ManagingEpisodes where EpisodeType == PodcastEpisode {
  public func getOrCreatePodcastEpisode(_ episode: PodcastEpisode) async throws -> PodcastEpisode {
    episode
  }
}

extension ManagingEpisodes where EpisodeType == ListablePodcastEpisode {
  public func getOrCreatePodcastEpisode(_ episode: ListablePodcastEpisode) async throws
    -> PodcastEpisode
  {
    try await episode.getPodcastEpisode()
  }

  public func tagIDs(for episode: ListablePodcastEpisode) -> Set<Tag.ID>? { episode.tagIDs }
}

extension ManagingEpisodes where EpisodeType == ListedEpisode {
  public func getOrCreatePodcastEpisode(_ episode: ListedEpisode) async throws -> PodcastEpisode {
    try await episode.getOrCreatePodcastEpisode()
  }

  public func tagIDs(for episode: ListedEpisode) -> Set<Tag.ID>? { episode.tagIDs }
}

extension ManagingEpisodes where EpisodeType == OnDeck {
  public func tagIDs(for episode: OnDeck) -> Set<Tag.ID>? { episode.tagIDs }
}
