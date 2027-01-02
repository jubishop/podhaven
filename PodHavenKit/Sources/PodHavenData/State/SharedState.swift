// Copyright Justin Bishop, 2025

public import CoreMedia
public import FactoryKit
import Foundation
public import IdentifiedCollections
import Logging
public import PodHavenKit
public import SwiftUI
public import Tagged

extension Container {
  public var sharedState: Factory<SharedState> {
    Factory(self) { SharedState() }.scope(.cached)
  }
}

public struct SharedState: Sendable {
  private static let log = Log.as(LogSubsystem.State.shared)

  // MARK: - Persisted State

  // Only StateManager should write this.
  @PersistedBroadcast(Container.shared.currentEpisodeID()) public var currentEpisodeID: Episode.ID?

  // Persisted so the Up Next "Recommended" section seeds from the prior
  // session on cold launch instead of sitting empty until the engine warms.
  @PersistedBroadcast("recommendedEpisodePool") public var recommendedEpisodePool: [Episode.ID] = []

  // MARK: - In-Memory State (Observable Broadcasts)

  @Broadcasted public var downloadProgress: [Episode.ID: Double] = [:]
  @Broadcasted public var scenePhase: ScenePhase = .active
  @Broadcasted public var thermalPressure: ThermalPressure = .nominal
  // Only StateManager should write this. Use `.notifyAlways`, not `.equatable`:
  // artwork loads as an artwork-only write that `==` can't detect, and the
  // observation task's guarded no-op writes must still wake observers.
  @Broadcasted(duplicates: .notifyAlways) public var onDeck: OnDeck? = nil
  @Broadcasted public var playbackStatus: PlaybackStatus = .stopped
  // When set, PlayManager stops at the current episode's end instead of
  // auto-advancing, then clears this back to false (single-use sleep stop).
  @Broadcasted public var stopAfterCurrentEpisode: Bool = false
  @Broadcasted public var quietAudioProtectionOverride: QuietAudioProtectionOverride? = nil
  @Broadcasted public var silenceOverride: SilenceOverride? = nil
  @Broadcasted public var silenceSourceRejection: SilenceSourceRejection? = nil
  @Broadcasted public var playRate: Float = 1.0
  @Broadcasted public var tags: IdentifiedArrayOf<Tag> = []
  // Only StateManager should write this. Mirrors the smartList table so
  // Navigation can resolve a smartList destination synchronously.
  @Broadcasted public var smartLists: IdentifiedArrayOf<SmartList> = []
  @Broadcasted public var queuedPodcastEpisodes: [ListablePodcastEpisode] = []

  public var effectiveSilenceMode: SilenceMode {
    var temporary: SilenceMode?
    if let silenceOverride, silenceOverride.episodeID == currentEpisodeID {
      temporary = silenceOverride.mode
    }
    return SilenceMode.resolve(
      temporary: temporary,
      podcast: onDeck?.silenceMode,
      global: Container.shared.userSettings().silenceMode
    )
  }

  public var effectiveQuietAudioProtection: QuietAudioProtection {
    var temporary: QuietAudioProtection?
    if let quietAudioProtectionOverride, quietAudioProtectionOverride.episodeID == currentEpisodeID
    {
      temporary = quietAudioProtectionOverride.protection
    }
    return QuietAudioProtection.resolve(
      temporary: temporary,
      podcast: onDeck?.quietAudioProtection,
      global: Container.shared.userSettings().quietAudioProtection
    )
  }

  // MARK: - Download Progress

  public func updateDownloadProgress(for episodeID: Episode.ID, progress: Double) {
    Assert.precondition(
      progress >= 0 && progress <= 1,
      "progress must be between 0 and 1 but is \(progress)?"
    )

    Self.log.trace("updating progress for \(episodeID): \(progress)")
    $downloadProgress.update { $0[episodeID] = progress }
  }

  public func clearDownloadProgress(for episodeID: Episode.ID) {
    Self.log.debug("clearing progress for \(episodeID)")
    $downloadProgress.update { _ = $0.removeValue(forKey: episodeID) }
  }

  // MARK: - Queue

  public func setQueuedPodcastEpisodes(_ episodes: [ListablePodcastEpisode]) {
    $queuedPodcastEpisodes.new(episodes)
  }

  public var queueCount: Int {
    queuedPodcastEpisodes.count
  }

  public var queuedEpisodeIDs: Set<Episode.ID> {
    Set(queuedPodcastEpisodes.map(\.id))
  }

  public var maxQueuePosition: Int? {
    queueCount > 0 ? queueCount - 1 : nil
  }

  // MARK: - Recommendations

  public func setRecommendedEpisodePool(_ episodeIDs: [Episode.ID]) {
    $recommendedEpisodePool.new(episodeIDs)
  }

  // MARK: - On-Deck & Playing Checks

  // Identity checks read `currentEpisodeID`, never `onDeck`: playback time
  // updates rewrite `onDeck`, so reading it here would
  // pull every tick into the tracked region of any view that only cares about
  // which episode is current. `currentEpisodeID` moves only on episode
  // transitions, set in lockstep with `onDeck` by `StateManager`.
  public func isOnDeck(_ episode: any EpisodeFoundational) -> Bool {
    guard let episodeID = episode.episodeID else { return false }
    return currentEpisodeID == episodeID
  }

  // Live position for the on-deck episode, stored position otherwise. Only the
  // on-deck row reads `onDeck`, so other rows skip its per-tick updates.
  public func playbackPosition(of episode: any EpisodeFoundational) -> CMTime {
    guard isOnDeck(episode), let onDeck, onDeck.id == episode.episodeID else {
      return episode.currentTime
    }
    return onDeck.currentTime
  }

  public func isEpisodePlaying(_ episode: any EpisodeFoundational) -> Bool {
    guard playbackStatus.playing else { return false }
    return isOnDeck(episode)
  }

  public func isEpisodePlaying(_ episodeID: Episode.ID) -> Bool {
    guard playbackStatus.playing else { return false }
    return currentEpisodeID == episodeID
  }

  // MARK: - State Setters

  public func setPlaybackStatus(_ status: PlaybackStatus) {
    $playbackStatus.new(status)
  }

  public func setStopAfterCurrentEpisode(_ enabled: Bool) {
    $stopAfterCurrentEpisode.new(enabled)
  }

  // Until the episode changes, these replace its podcast's and the user's own settings.
  public func selectSilenceMode(_ mode: SilenceMode) {
    guard let currentEpisodeID else { return }
    $silenceOverride.new(SilenceOverride(episodeID: currentEpisodeID, mode: mode))
  }

  public func selectQuietAudioProtection(_ protection: QuietAudioProtection) {
    guard let currentEpisodeID else { return }
    $quietAudioProtectionOverride.new(
      QuietAudioProtectionOverride(episodeID: currentEpisodeID, protection: protection)
    )
  }

  public func clearTemporarySilenceState() {
    $silenceOverride.new(nil)
    $quietAudioProtectionOverride.new(nil)
    $silenceSourceRejection.new(nil)
  }

  public func setPlayRate(_ rate: Float) {
    guard rate > 0 else { return }
    $playRate.new(rate)
  }

  public func setTags(_ tags: IdentifiedArrayOf<Tag>) {
    $tags.new(tags)
  }

  public func setSmartLists(_ smartLists: IdentifiedArrayOf<SmartList>) {
    $smartLists.new(smartLists)
  }

  public func setThermalPressure(_ pressure: ThermalPressure) {
    $thermalPressure.new(pressure)
  }

  // MARK: - Initialization

  fileprivate init() {}
}
