// Copyright Justin Bishop, 2026

public import Foundation
import Logging
import PodHavenKit

extension PlayManager {
  enum PendingPlaybackRequest {
    case none
    case play(Episode.ID)
    // A play whose load stopped before its audio session was ready, which the
    // first foreground retries.
    case deferred(Episode.ID)

    var episodeID: Episode.ID? {
      switch self {
      case .none: nil
      case .play(let episodeID), .deferred(let episodeID): episodeID
      }
    }

    var isPlay: Bool {
      guard case .play = self else { return false }
      return true
    }
  }

  public func restorePersistedEpisodeIfNeeded(preserving requestID: UUID) async {
    guard playbackRequestRevision == requestID else { return }
    guard sharedState.onDeck == nil else { return }
    guard let currentEpisodeID = sharedState.currentEpisodeID else { return }
    guard case .none = onDeckRecoveryState else { return }

    Self.log.info("Loading persisted episode \(currentEpisodeID)")
    do {
      let podcastEpisode = try await repo.podcastEpisode(currentEpisodeID)
      guard playbackRequestRevision == requestID,
        sharedState.onDeck == nil,
        sharedState.currentEpisodeID == currentEpisodeID,
        case .none = onDeckRecoveryState
      else { return }
      guard let podcastEpisode else {
        Self.log.warning("Persisted episode \(currentEpisodeID) not found in database")
        stateManager.clearOnDeck()
        return
      }
      try await load(podcastEpisode, preserving: requestID)
    } catch {
      Self.log.caughtError(
        "restorePersistedEpisodeIfNeeded: failed to load persisted episode \(currentEpisodeID)",
        error
      )
    }
  }

  // A load that stops before its audio session is ready leaves its play to the
  // first foreground, and the on-deck episode gets back the play request that the
  // load's request superseded, directly or through in-flight loads it superseded.
  func deferPlayback(
    of episodeID: Episode.ID,
    from supersededRequests: Set<UUID>,
    to requestID: UUID
  ) async {
    guard playbackRequestRevision == requestID, sharedState.onDeck?.id != episodeID else { return }
    if case .play(episodeID) = pendingPlaybackRequest {
      Self.log.info("Deferring playback of episode \(episodeID)")
      pendingPlaybackRequest = .deferred(episodeID)
    }
    await podAVPlayer.transferPlaybackRequest(from: supersededRequests, to: requestID)
  }

  private func restorePendingPlaybackRequestIfNeeded(preserving requestID: UUID) async {
    guard playbackRequestRevision == requestID else { return }
    guard let episodeID = pendingPlaybackRequest.episodeID else { return }
    guard sharedState.onDeck?.id != episodeID else { return }

    Self.log.info("Loading episode \(episodeID) for pending playback")
    do {
      let podcastEpisode = try await repo.podcastEpisode(episodeID)
      guard playbackRequestRevision == requestID,
        pendingPlaybackRequest.episodeID == episodeID
      else { return }
      guard let podcastEpisode else {
        Self.log.warning("Pending episode \(episodeID) not found in database")
        pendingPlaybackRequest = .none
        if sharedState.onDeck == nil && sharedState.currentEpisodeID == episodeID {
          stateManager.clearOnDeck()
        }
        return
      }
      try await load(podcastEpisode, preserving: requestID)
    } catch {
      Self.log.caughtError(
        "restorePendingPlaybackRequestIfNeeded: failed to load episode \(episodeID)",
        error
      )
    }
  }

  public func restorePersistedEpisodeForForeground() async {
    let requestID = playbackRequestRevision
    await restorePendingPlaybackRequestIfNeeded(preserving: requestID)
    guard playbackRequestRevision == requestID else { return }
    if let episodeID = pendingPlaybackRequest.episodeID {
      guard sharedState.onDeck?.id == episodeID else {
        Self.log.info("Pending playback for episode \(episodeID) remains deferred")
        return
      }
      pendingPlaybackRequest = .play(episodeID)
      await fulfillPendingPlaybackRequest(preserving: requestID)
      return
    }

    await restorePersistedEpisodeIfNeeded(preserving: requestID)
    await fulfillPendingPlaybackRequest(preserving: requestID)
  }

  func fulfillPendingPlaybackRequest(preserving requestID: UUID) async {
    let player = await podAVPlayer
    guard playbackRequestRevision == requestID else { return }
    guard case .play(let episodeID) = pendingPlaybackRequest else { return }
    guard let onDeck = sharedState.onDeck else {
      if sharedState.currentEpisodeID == episodeID {
        Self.log.info("play: deferring episode \(episodeID) until persisted playback is restored")
      } else {
        pendingPlaybackRequest = .none
        Self.log.warning("play: nothing to play")
      }
      return
    }
    guard onDeck.id == episodeID else {
      pendingPlaybackRequest = .none
      Self.log.warning(
        "play: dropping stale request for episode \(episodeID); on-deck episode is \(onDeck.id)"
      )
      return
    }

    pendingPlaybackRequest = .none
    await player.play(requestID: requestID)
  }
}
