// Copyright Justin Bishop, 2026

import Foundation
import Logging
import PodHavenKit

package enum OnDeckRecoveryState: Equatable {
  package enum Cause {
    case failedRestore
    case mediaServicesReset
  }

  case none
  // A nil rate reloads the episode at its default rate.
  case awaitingUserAction(Episode.ID, Cause, rate: Float?)
}

extension PlayManager {
  public var onDeckRecoveryEpisodeID: Episode.ID? {
    guard case .awaitingUserAction(let episodeID, _, _) = onDeckRecoveryState else { return nil }
    return episodeID
  }

  // The rate the recovery reload applies, which On Deck shows until then.
  func onDeckRecoveryRate(for podcastEpisode: PodcastEpisode) -> Float? {
    guard case .awaitingUserAction(podcastEpisode.id, _, let rate) = onDeckRecoveryState else {
      return nil
    }
    return rate ?? defaultRate(for: podcastEpisode)
  }

  // Until Play reloads a recovery episode, the player has no item, so On Deck
  // holds the episode's position.
  func onDeckAwaitingRecoveryReload() async -> OnDeck? {
    guard onDeckRecoveryEpisodeID != nil, await podAVPlayer.episodeID == nil,
      let onDeck = sharedState.onDeck, onDeck.id == onDeckRecoveryEpisodeID
    else { return nil }
    return onDeck
  }

  // Runs before the load claims its transition, so it records the incoming
  // episode for a play that arrives meanwhile.
  func onDeckRecoveryEpisode(
    whenLoading podcastEpisode: PodcastEpisode
  ) async throws -> PodcastEpisode? {
    guard let recoveryEpisodeID = onDeckRecoveryEpisodeID else { return nil }
    guard recoveryEpisodeID != podcastEpisode.id else { return podcastEpisode }
    let requestID = playbackRequestRevision
    onDeckRecoveryLookup = (podcastEpisode.id, requestID)
    defer {
      if onDeckRecoveryLookup?.requestID == requestID { onDeckRecoveryLookup = nil }
    }
    return try await repo.podcastEpisode(recoveryEpisodeID)
  }

  func beginMediaServicesRecovery(interruptedEpisodeID: Episode.ID?, rate: Float?) {
    pendingPlaybackRequest = .none
    NowPlayingInfo.clear()
    onDeckBecameCurrentAt = nil

    if let interruptedEpisodeID {
      onDeckRecoveryState = .awaitingUserAction(
        interruptedEpisodeID,
        .mediaServicesReset,
        rate: rate
      )
    } else {
      onDeckRecoveryState = .none
      stateManager.clearOnDeck()
    }
    setStatus(sharedState.onDeck == nil ? .stopped : .paused)
    Task { @MainActor in CommandCenter.updateNextTrack() }
  }

  func beginFailedRestoreRecovery(_ podcastEpisode: PodcastEpisode) async {
    onDeckRecoveryState = .awaitingUserAction(podcastEpisode.id, .failedRestore, rate: nil)
    await restoreOnDeckRecoveryPresentation(podcastEpisode)
  }

  func restoreOnDeckRecovery(
    afterFailedLoad recoveryEpisode: PodcastEpisode,
    unlessSuperseded isCurrent: () -> Bool
  ) async {
    let podcastEpisode: PodcastEpisode
    do {
      podcastEpisode = try await latestOnDeckRecoveryEpisode(recoveryEpisode)
    } catch {
      Self.log.caughtError(
        "restoreOnDeckRecovery: failed to read latest episode \(recoveryEpisode.id)",
        error
      )
      podcastEpisode = recoveryEpisode
    }
    // A newer load that started during the read owns On Deck and the queue.
    guard isCurrent() else { return }
    await restoreOnDeckRecoveryPresentation(podcastEpisode)
  }

  func restoreOnDeckRecoveryPresentation(_ podcastEpisode: PodcastEpisode) async {
    guard let rate = onDeckRecoveryRate(for: podcastEpisode) else { return }
    stateManager.setOnDeck(podcastEpisode)
    sharedState.setPlayRate(rate)
    fetchImage(for: podcastEpisode)
    onDeckBecameCurrentAt = nil
    setStatus(.paused)
    Task { @MainActor in CommandCenter.updateNextTrack() }

    do {
      try await queue.dequeue(podcastEpisode.id)
    } catch {
      Self.log.caughtError(
        "restoreOnDeckRecoveryPresentation: failed to dequeue episode \(podcastEpisode.id)",
        error
      )
    }
  }

  func completeOnDeckRecovery() {
    onDeckRecoveryState = .none
  }

  func reloadOnDeckRecoveryIfNeeded(for episodeID: Episode.ID, preserving requestID: UUID)
    async -> Bool
  {
    guard playbackRequestRevision == requestID else { return false }
    guard onDeckRecoveryEpisodeID == episodeID else { return true }

    await onDeckRecoveryPositionSave?.value
    do {
      let podcastEpisode = try await repo.podcastEpisode(episodeID)
      // Finishing or deleting the episode ends its reload without a new playback request.
      guard playbackRequestRevision == requestID, onDeckRecoveryEpisodeID == episodeID
      else { return false }
      guard let podcastEpisode else {
        Self.log.warning("On-deck recovery episode \(episodeID) not found in database")
        onDeckRecoveryState = .none
        pendingPlaybackRequest = .none
        stateManager.clearOnDeck()
        setStatus(.stopped)
        return false
      }
      let loaded = try await load(podcastEpisode, preserving: requestID)
      guard playbackRequestRevision == requestID else { return false }
      guard loaded else {
        pendingPlaybackRequest = .none
        return false
      }
      return true
    } catch {
      Self.log.caughtError(
        "play: failed to reload on-deck recovery episode \(episodeID)",
        error
      )
      // An ended reload is no failure to report.
      guard playbackRequestRevision == requestID, onDeckRecoveryEpisodeID == episodeID
      else { return false }
      pendingPlaybackRequest = .none
      await showAlert(nil, ErrorKit.message(for: error))
      return false
    }
  }

  // A recovery seek's save can land after a caller, such as the asset load,
  // reads the episode, so this returns the episode as the saves leave it.
  func latestOnDeckRecoveryEpisode(_ podcastEpisode: PodcastEpisode) async throws
    -> PodcastEpisode
  {
    guard let save = onDeckRecoveryPositionSave else { return podcastEpisode }
    await save.value
    return try await repo.podcastEpisode(podcastEpisode.id) ?? podcastEpisode
  }

  func clearOnDeckRecoveryIfDeleted(_ episodeIDs: Set<Episode.ID>) {
    guard let episodeID = onDeckRecoveryEpisodeID, episodeIDs.contains(episodeID) else {
      return
    }
    onDeckRecoveryState = .none
  }

  func clearOnDeckRecovery(for episodeID: Episode.ID) {
    guard onDeckRecoveryEpisodeID == episodeID else { return }
    onDeckRecoveryState = .none
  }

  func clearOnDeckRecovery() {
    onDeckRecoveryState = .none
  }
}
