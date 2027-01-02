// Copyright Justin Bishop, 2025

public import CoreMedia
public import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import Logging
import PodHavenKit

#if canImport(UIKit)
public import Tagged
public import UIKit
#endif

extension Container {
  public var stateManager: Factory<StateManager> {
    Factory(self) { StateManager() }.scope(.cached)
  }
}

public struct StateManager: Sendable {
  @DynamicInjected(\.longLivedTasks) private var longLivedTasks
  @DynamicInjected(\.observatory) private var observatory
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.sleeper) private var sleeper

  private static let log = Log.as(LogSubsystem.State.manager)

  private let startOnce = Once()
  private let onDeckObservationTask = ThreadSafe<Task<Void, Never>?>(nil)

  // MARK: - Initialization

  fileprivate init() {}

  public func start() {
    startOnce.run {
      Self.log.debug("start: executing")

      startObservingQueuedPodcastEpisodes()
      startObservingTags()
      startObservingSmartLists()
    }
  }

  // MARK: - On Deck

  public func setOnDeck(_ podcastEpisode: PodcastEpisode) {
    guard sharedState.onDeck?.id != podcastEpisode.id else { return }

    onDeckObservationTask()?.cancel()

    // Set onDeck and currentEpisodeID immediately so callers can rely on them being set
    sharedState.currentEpisodeID = podcastEpisode.id
    sharedState.$onDeck.new(OnDeck(from: podcastEpisode))

    // Observe for updates (e.g., if episode is marked finished, cached, etc.)
    onDeckObservationTask(
      longLivedTasks.run {
        var retryDelay: Duration = .seconds(1)
        while !Task.isCancelled {
          do {
            for try await observed in observatory.onDeck(podcastEpisode.id) {
              guard !Task.isCancelled else { return }
              retryDelay = .seconds(1)

              if var observed {
                // Observatory emits OnDeck with artwork = nil,
                // currentTime = .zero, and maxPlaybackTime = .zero;
                // restore them from current state.
                //
                // The id guard keeps an in-flight emission from resurrecting a
                // slot that clearOnDeck (or a switch to another episode)
                // already changed: cancellation races the emission, so this
                // task can still run after the slot moved on.
                sharedState.$onDeck.update { onDeck in
                  guard onDeck?.id == podcastEpisode.id else { return }
                  #if canImport(UIKit)
                  observed.artwork = onDeck?.artwork
                  #endif
                  observed.currentTime = onDeck?.currentTime ?? .zero
                  observed.maxPlaybackTime = onDeck?.maxPlaybackTime ?? .zero
                  onDeck = observed
                }
              } else {
                sharedState.$onDeck.update { onDeck in
                  guard onDeck?.id == podcastEpisode.id else { return }
                  onDeck = nil
                }
              }
            }
          } catch {
            Self.log.caughtError(
              "setOnDeck: observation failed for episode \(podcastEpisode.id)",
              error
            )
            try? await sleeper.sleep(for: retryDelay)
            retryDelay = min(retryDelay * 2, .seconds(60))
          }
        }
      }
    )
  }

  public func clearOnDeck() {
    onDeckObservationTask()?.cancel()
    sharedState.currentEpisodeID = nil
    sharedState.$onDeck.new(nil)
  }

  #if canImport(UIKit)
  // MARK: - Artwork

  public func setArtwork(_ artwork: UIImage, for episodeID: Episode.ID) {
    sharedState.$onDeck.update { onDeck in
      guard onDeck?.id == episodeID else { return }
      onDeck?.artwork = artwork
    }
  }
  #endif

  // MARK: - Current Time

  public func setCurrentTime(_ currentTime: CMTime) {
    sharedState.$onDeck.update { onDeck in
      onDeck?.currentTime = currentTime
      // Keep the in-memory peak in lockstep with playback so the UI has a
      // live reading; DB catch-up happens via repo.updateCurrentTime's MAX.
      if let current = onDeck?.maxPlaybackTime, currentTime.seconds > current.seconds {
        onDeck?.maxPlaybackTime = currentTime
      }
    }
  }

  // MARK: - Observations

  private func startObservingTags() {
    longLivedTasks.run {
      var retryDelay: Duration = .seconds(1)
      while !Task.isCancelled {
        do {
          for try await tags in observatory.tags() {
            guard !Task.isCancelled else { return }
            retryDelay = .seconds(1)
            Self.log.debug("Updating observed tags: \(tags.count) tags")
            sharedState.setTags(tags)
          }
        } catch {
          Self.log.caughtError("startObservingTags: observation failed", error)
          try? await sleeper.sleep(for: retryDelay)
          retryDelay = min(retryDelay * 2, .seconds(60))
        }
      }
    }
  }

  private func startObservingSmartLists() {
    longLivedTasks.run {
      var retryDelay: Duration = .seconds(1)
      while !Task.isCancelled {
        do {
          for try await smartLists in observatory.smartLists() {
            guard !Task.isCancelled else { return }
            retryDelay = .seconds(1)
            Self.log.debug("Updating observed smart lists: \(smartLists.count) lists")
            sharedState.setSmartLists(IdentifiedArray(uniqueElements: smartLists))
          }
        } catch {
          Self.log.caughtError("startObservingSmartLists: observation failed", error)
          try? await sleeper.sleep(for: retryDelay)
          retryDelay = min(retryDelay * 2, .seconds(60))
        }
      }
    }
  }

  private func startObservingQueuedPodcastEpisodes() {
    longLivedTasks.run {
      var retryDelay: Duration = .seconds(1)
      while !Task.isCancelled {
        do {
          for try await queuedPodcastEpisodes in observatory.queuedPodcastEpisodes() {
            guard !Task.isCancelled else { return }
            retryDelay = .seconds(1)
            Self.log.debug("Updating observed queue: \(queuedPodcastEpisodes.count) episodes")
            sharedState.setQueuedPodcastEpisodes(queuedPodcastEpisodes)
          }
        } catch {
          Self.log.caughtError("startObservingQueuedPodcastEpisodes: observation failed", error)
          try? await sleeper.sleep(for: retryDelay)
          retryDelay = min(retryDelay * 2, .seconds(60))
        }
      }
    }
  }
}
