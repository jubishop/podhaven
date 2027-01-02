// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Intents
import Logging
import PodHavenData
import PodHavenKit
import Tagged

extension Container {
  var siriAuthorizationStatus: Factory<@Sendable () -> INSiriAuthorizationStatus> {
    Factory(self) { { INPreferences.siriAuthorizationStatus() } }
  }

  var siriAuthorized: Factory<@Sendable () -> Bool> {
    Factory(self) {
      let status = self.siriAuthorizationStatus()
      return { status() == .authorized }
    }
  }

  @MainActor var siriPlayback: Factory<SiriPlayback> {
    Factory(self) { SiriPlayback() }.scope(.cached)
  }
}

// Plays what Siri asks for by either route. Both share one handoff, so the same request arriving
// on each plays once.
@MainActor
final class SiriPlayback {
  private typealias Handoff = PlaybackHandoff<SiriRequestOutcome>

  @DynamicInjected(\.appLauncher) private var appLauncher
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.siriLibrary) private var siriLibrary
  @DynamicInjected(\.siriRequestDiagnostics) private var siriRequestDiagnostics
  private static let log = Log.as(LogSubsystem.Siri.playback)
  private let handoff = Handoff(failure: .failed, superseded: .superseded, timedOut: .timedOut)
  private var presentation: (id: UUID, show: () -> Void)?

  lazy var handler = SiriMediaIntentHandler(
    catalog: {
      try await Container.shared.appDB().siriCatalogPublished()
      return try await Container.shared.siriCatalogFile().read()
    },
    authorized: { Container.shared.siriAuthorized()() },
    diagnostic: {
      Container.shared.siriResolutionDiagnostics().record($0)
      Container.shared.siriRequestDiagnostics().resolved($0)
    },
    playback: { operationID, completion in
      Container.shared.siriPlayback().begin(operationID: operationID, completion: completion)
    }
  )

  fileprivate init() {}

  func connectPresentation(id: UUID, show: @escaping () -> Void) {
    presentation = (id, show)
  }

  func disconnectPresentation(id: UUID) {
    if presentation?.id == id { presentation = nil }
  }

  // MARK: - SiriKit

  private func begin(
    operationID: UUID,
    completion: @escaping SiriMediaIntentHandler.Completion
  ) -> SiriMediaIntentHandler.PlaybackSelection {
    let id = siriRequestDiagnostics.beginPlayback(.siriKit, operationID: operationID)
    let request = begin { [siriRequestDiagnostics] outcome in
      siriRequestDiagnostics.finish(id, outcome)
      let code: INPlayMediaIntentResponseCode =
        switch outcome {
        case .played: .success
        case .noUnplayedEpisode: .failureNoUnplayedContent
        default: .failure
        }
      completion(INPlayMediaIntentResponse(code: code, userActivity: nil))
    }
    let showNowPlaying = presentation?.show
    return { [weak self, weak request] selection in
      guard let self, let request, handoff.request === request else { return }
      guard let selection else {
        handoff.finish(request)
        return
      }
      perform(request, "media=\(selection.identity.id)") { playback in
        try await playback.play(selection, for: request, showNowPlaying: showNowPlaying)
      }
    }
  }

  private func play(
    _ selection: SiriMediaSelection,
    for request: Handoff.Request,
    showNowPlaying: (() -> Void)?
  ) async throws -> SiriRequestOutcome {
    let identity = selection.identity
    let episode: PodcastEpisode
    switch identity.kind {
    case .episode:
      guard let found = try await repo.podcastEpisode(Episode.ID(identity.id)) else {
        Self.log.notice("Siri episode not found: media=\(identity.id)")
        return .missing
      }
      guard found.feedURL.absoluteString == identity.feed,
        found.episode.guid.rawValue == identity.guid,
        "\(found.title) — \(found.podcastTitle)" == selection.title
      else {
        Self.log.notice("Siri episode changed since cataloging: media=\(identity.id)")
        return .missing
      }
      episode = found
    case .podcast:
      let podcastID = Podcast.ID(identity.id)
      guard let podcast = try await repo.podcast(podcastID) else {
        Self.log.notice("Siri podcast not found: media=\(identity.id)")
        return .missing
      }
      guard podcast.feedURL.absoluteString == identity.feed,
        podcast.title == selection.title
      else {
        Self.log.notice("Siri podcast changed since cataloging: media=\(identity.id)")
        return .missing
      }
      guard let chosen = try await episodeToPlay(from: podcastID)
      else { return .noUnplayedEpisode }
      episode = chosen
    }
    guard isUnchanged(request) else {
      Self.log.info("Siri playback superseded before loading: media=\(identity.id)")
      return .superseded
    }
    guard Container.shared.siriAuthorized()() else {
      Self.log.notice("Siri authorization revoked before loading: media=\(identity.id)")
      return .unauthorized
    }
    guard
      try await Container.shared.siriCatalogFile().read().generation
        == selection.catalogGeneration
    else {
      Self.log.debug("Siri library changed before playback: media=\(selection.identity.id)")
      return .missing
    }
    guard isUnchanged(request) else {
      Self.log.info("Siri playback superseded before playing: media=\(identity.id)")
      return .superseded
    }
    guard Container.shared.siriAuthorized()() else {
      Self.log.notice("Siri authorization revoked before playing: media=\(identity.id)")
      return .unauthorized
    }
    return try await play(episode, for: request, showNowPlaying: showNowPlaying)
  }

  // MARK: - App Intents

  func play(_ media: SiriLibrary.Media) async -> SiriRequestOutcome {
    await play(.appIntents, "media=\(media.id)") { playback, request, showNowPlaying in
      try await playback.play(media, for: request, showNowPlaying: showNowPlaying)
    }
  }

  // Plays the current episode, or else the top of Up Next.
  func resume() async -> SiriRequestOutcome {
    await play(.appShortcut, "resume") { playback, request, showNowPlaying in
      try await playback.playUnnamed(for: request, showNowPlaying: showNowPlaying)
    }
  }

  // Finishes the current episode and plays what follows, as the Next Track button does.
  func playNext() async -> SiriRequestOutcome {
    await play(.appShortcut, "next") { playback, request, showNowPlaying in
      // An episode that is still loading may not have cleared the one it replaces yet.
      guard let currentID = playback.sharedState.currentEpisodeID,
        await playback.playManager.episodeIDToPlay == currentID
      else { return try await playback.playUnnamed(for: request, showNowPlaying: showNowPlaying) }
      return try await playback.finish(currentID, for: request, showNowPlaying: showNowPlaying)
    }
  }

  private func play(
    _ system: SiriRequestDiagnostics.System,
    _ description: String,
    _ body:
      @escaping @MainActor (SiriPlayback, Handoff.Request, (() -> Void)?) async throws ->
      SiriRequestOutcome
  ) async -> SiriRequestOutcome {
    let id = siriRequestDiagnostics.beginPlayback(system)
    let showNowPlaying = presentation?.show
    return await withCheckedContinuation { continuation in
      let request = begin { [siriRequestDiagnostics] outcome in
        siriRequestDiagnostics.finish(id, outcome)
        continuation.resume(returning: outcome)
      }
      perform(request, description) { playback in
        try await body(playback, request, showNowPlaying)
      }
    }
  }

  private func playUnnamed(
    for request: Handoff.Request,
    showNowPlaying: (() -> Void)?
  ) async throws -> SiriRequestOutcome {
    guard let episode = try await siriLibrary.unnamedEpisode() else { return .nothingToPlay }
    return try await play(.episode(episode.id), for: request, showNowPlaying: showNowPlaying)
  }

  private func play(
    _ media: SiriLibrary.Media,
    for request: Handoff.Request,
    showNowPlaying: (() -> Void)?
  ) async throws -> SiriRequestOutcome {
    let episode: PodcastEpisode
    switch media {
    case .episode(let episodeID):
      guard let found = try await repo.podcastEpisode(episodeID) else { return .missing }
      episode = found
    case .podcast(let podcastID):
      guard let chosen = try await episodeToPlay(from: podcastID)
      else { return try await nothingToPlay(from: podcastID) }
      episode = chosen
    }
    guard isUnchanged(request) else {
      Self.log.info("Siri playback superseded before playing: media=\(media.id)")
      return .superseded
    }
    return try await play(episode, for: request, showNowPlaying: showNowPlaying)
  }

  private func finish(
    _ currentID: Episode.ID,
    for request: Handoff.Request,
    showNowPlaying: (() -> Void)?
  ) async throws -> SiriRequestOutcome {
    // Finishing needs the episode loaded, which another app's audio can prevent at launch.
    await playManager.restorePersistedEpisodeIfNeeded(preserving: request.revision)
    guard isUnchanged(request) else {
      Self.log.info("Siri playback superseded before finishing: episode=\(currentID)")
      return .superseded
    }
    guard sharedState.onDeck?.id == currentID else {
      Self.log.notice("Siri can't finish an episode that isn't loaded: episode=\(currentID)")
      return .unavailable
    }
    let stopsAfterEpisode = sharedState.stopAfterCurrentEpisode
    // A task of its own, since stopping partway could finish the episode without moving on.
    await Task { [playManager] in
      await playManager.finishEpisode(currentID, requestID: request.playbackID)
    }
    .value
    guard handoff.isCurrent(request), playManager.playbackRequestRevision == request.playbackID
    else {
      Self.log.info("Siri playback superseded while finishing: episode=\(currentID)")
      return .superseded
    }
    if let nextID = sharedState.currentEpisodeID {
      return await awaitPlaying(nextID, for: request, showNowPlaying: showNowPlaying)
    }
    Self.log.info("Siri finished an episode that nothing followed: episode=\(currentID)")
    if stopsAfterEpisode { return .stoppedAfterEpisode }
    // One still there failed to load.
    return try await queue.nextEpisode == nil ? .nothingToPlay : .unavailable
  }

  // Adds to Up Next, leaving what is playing alone.
  func queue(
    _ media: SiriLibrary.Media,
    at location: SiriRequestRecord.QueueLocation
  ) async -> SiriRequestOutcome {
    let id = siriRequestDiagnostics.beginPlayback(.appIntents, queue: location)
    let outcome: SiriRequestOutcome
    do {
      outcome = try await addToQueue(media, at: location)
    } catch {
      Self.log.caughtError("Siri queueing failed: media=\(media.id)", error)
      outcome = .failed
    }
    siriRequestDiagnostics.finish(id, outcome)
    return outcome
  }

  private func addToQueue(
    _ media: SiriLibrary.Media,
    at location: SiriRequestRecord.QueueLocation
  ) async throws -> SiriRequestOutcome {
    await appLauncher.prepareForPlayback()
    let episodeID: Episode.ID
    switch media {
    case .episode(let id):
      guard try await repo.podcastEpisode(id) != nil else { return .missing }
      episodeID = id
    case .podcast(let podcastID):
      // An episode being finished is still current, though a play would no longer start it.
      let currentID = await playManager.episodeIDToPlay ?? sharedState.currentEpisodeID
      guard
        let chosen = try await siriLibrary.newestUnfinishedEpisode(
          of: podcastID,
          besides: currentID
        )
      else { return try await nothingToPlay(from: podcastID) }
      episodeID = chosen
    }
    if location == .next {
      try await queue.unshift(episodeID)
    } else {
      try await queue.append(episodeID)
    }
    Self.log.info("Siri queued \(location.rawValue): episode=\(episodeID)")
    return .queued
  }

  // MARK: - Shared Playback

  private func begin(completion: @escaping (SiriRequestOutcome) -> Void) -> Handoff.Request {
    if handoff.request != nil {
      Self.log.info("Siri playback superseded by a newer Siri request")
    }
    return handoff.begin(
      completion: completion,
      replaced: { Self.log.info("Siri playback superseded by another playback request") },
      timedOut: { Self.log.error("Siri playback timed out") }
    )
  }

  private func perform(
    _ request: Handoff.Request,
    _ description: String,
    _ body: @escaping @MainActor (SiriPlayback) async throws -> SiriRequestOutcome
  ) {
    handoff.perform(request) { [weak self] request in
      guard let self else { return }
      do {
        let outcome = try await body(self)
        handoff.finish(request, outcome)
      } catch {
        Self.log.caughtError("Siri playback failed: \(description)", error)
      }
    }
  }

  private func isUnchanged(_ request: Handoff.Request) -> Bool {
    handoff.isCurrent(request) && playManager.playbackRequestRevision == request.revision
  }

  private func episodeToPlay(from podcastID: Podcast.ID) async throws -> PodcastEpisode? {
    try await repo.unfinishedEpisode(for: podcastID, preferring: playManager.episodeIDToPlay)
  }

  private func nothingToPlay(from podcastID: Podcast.ID) async throws -> SiriRequestOutcome {
    try await repo.podcast(podcastID) == nil ? .missing : .noUnplayedEpisode
  }

  private func play(
    _ episode: PodcastEpisode,
    for request: Handoff.Request,
    showNowPlaying: (() -> Void)?
  ) async throws -> SiriRequestOutcome {
    let result = try await handoff.play(episode, for: request)
    switch result {
    case .ready: break
    case .superseded, .unavailable:
      Self.log.notice("Siri playback \(result): episode=\(episode.id)")
      return result == .superseded ? .superseded : .unavailable
    }
    guard handoff.isCurrent(request) else {
      Self.log.info("Siri playback superseded after loading: episode=\(episode.id)")
      return .superseded
    }
    return await awaitPlaying(episode.id, for: request, showNowPlaying: showNowPlaying)
  }

  private func awaitPlaying(
    _ episodeID: Episode.ID,
    for request: Handoff.Request,
    showNowPlaying: (() -> Void)?
  ) async -> SiriRequestOutcome {
    let states = sharedState.$playbackStatus.stream()
    for await state in states {
      guard isPlaying(episodeID, for: request) else {
        Self.log.info("Siri playback superseded while starting: episode=\(episodeID)")
        return .superseded
      }
      if state.playing {
        guard await playManager.settledOnDeckID == episodeID, isPlaying(episodeID, for: request)
        else {
          Self.log.info("Siri playback superseded while settling: episode=\(episodeID)")
          return .superseded
        }
        showNowPlaying?()
        Self.log.info("Siri playback ready: episode=\(episodeID)")
        return .played
      }
      if state.stopped {
        Self.log.notice("Siri playback stopped before it started: episode=\(episodeID)")
        return .failed
      }
    }
    return .failed
  }

  private func isPlaying(_ episodeID: Episode.ID, for request: Handoff.Request) -> Bool {
    handoff.isCurrent(request) && playManager.playbackRequestRevision == request.playbackID
      && sharedState.currentEpisodeID == episodeID
  }
}
