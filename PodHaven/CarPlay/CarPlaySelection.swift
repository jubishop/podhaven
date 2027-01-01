// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Logging
import PodHavenData
import PodHavenKit

extension Container {
  @MainActor var carPlaySelection: Factory<CarPlaySelection> {
    Factory(self) { CarPlaySelection() }
  }
}

@MainActor
final class CarPlaySelection {
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sharedState) private var sharedState
  private static let log = Log.as(LogSubsystem.CarPlay.selection)
  private enum ConnectionState { case connected, disconnected }
  private var connectionState = ConnectionState.disconnected
  private let handoff = PlaybackHandoff<Void>(failure: ())
  private var pendingEpisodeID: Episode.ID?
  var showNowPlaying: (() -> Void)?
  var showError: ((String) -> Void)?

  fileprivate init() {}

  func connect() { connectionState = .connected }

  func select(_ episodeID: Episode.ID, completion: @escaping () -> Void) {
    guard connectionState == .connected else {
      completion()
      return
    }
    if let request = handoff.request, pendingEpisodeID == episodeID {
      request.join { completion() }
      return
    }
    let request = handoff.begin(
      completion: { completion() },
      timedOut: { [weak self] in
        Self.log.error("CarPlay selection timed out: episode=\(episodeID)")
        self?.showError?("Playback is taking too long. Try again.")
      }
    )
    pendingEpisodeID = episodeID
    handoff.perform(request) { [weak self] request in
      await self?.play(episodeID, for: request)
    }
  }

  private func play(_ episodeID: Episode.ID, for request: PlaybackHandoff<Void>.Request) async {
    do {
      let episode = try await repo.podcastEpisode(episodeID)
      guard handoff.isCurrent(request) else { return }
      guard playManager.playbackRequestRevision == request.revision else { return }
      guard let episode else {
        Self.log.error("CarPlay selected episode no longer exists: episode=\(episodeID)")
        showError?("This episode is no longer available.")
        return
      }
      let selectedCurrent = sharedState.currentEpisodeID == episodeID
      if !selectedCurrent {
        let outcome = try await handoff.play(episode, for: request)
        guard handoff.isCurrent(request) else { return }
        switch outcome {
        case .superseded: return
        case .unavailable:
          showError?("Couldn't start this episode. Try again.")
          return
        case .ready: break
        }
      }
      let settledOnDeckID = await playManager.settledOnDeckID
      guard handoff.isCurrent(request) else { return }
      guard settledOnDeckID == episodeID else {
        if selectedCurrent { showError?("This episode is not ready. Try again.") }
        return
      }
      guard sharedState.currentEpisodeID == episodeID,
        [request.revision, request.playbackID].contains(playManager.playbackRequestRevision)
      else { return }
      showNowPlaying?()
    } catch {
      Self.log.caughtError("CarPlay selection failed: episode=\(episodeID)", error)
      guard handoff.isCurrent(request), !(error is CancellationError) else { return }
      guard [request.revision, request.playbackID].contains(playManager.playbackRequestRevision)
      else { return }
      showError?("Couldn't play this episode. Try again.")
    }
  }

  func cancel() { handoff.cancel() }

  func disconnect() {
    connectionState = .disconnected
    cancel()
    showNowPlaying = nil
    showError = nil
  }
}
