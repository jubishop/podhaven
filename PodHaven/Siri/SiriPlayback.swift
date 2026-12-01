// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Intents
import Logging
import Tagged

extension Container {
  var siriAuthorized: Factory<@Sendable () -> Bool> {
    Factory(self) { { INPreferences.siriAuthorizationStatus() == .authorized } }
  }

  @MainActor var siriPlayback: Factory<SiriPlayback> {
    Factory(self) { SiriPlayback() }.scope(.cached)
  }
}

@MainActor
final class SiriPlayback {
  private typealias Request = PlaybackHandoff<INPlayMediaIntentResponseCode>.Request

  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sharedState) private var sharedState
  private static let log = Log.as(LogSubsystem.Siri.playback)
  private let handoff = PlaybackHandoff<INPlayMediaIntentResponseCode>(failure: .failure)
  private var presentation: (id: UUID, show: () -> Void)?

  lazy var handler = SiriMediaIntentHandler(
    catalog: {
      try await Container.shared.appDB().siriCatalogPublished()
      return try await Container.shared.siriCatalogFile().read()
    },
    authorized: { Container.shared.siriAuthorized()() },
    diagnostic: { Container.shared.siriResolutionDiagnostics().record($0) },
    playback: { completion in
      Container.shared.siriPlayback().begin(completion: completion)
    }
  )

  fileprivate init() {}

  func connectPresentation(id: UUID, show: @escaping () -> Void) {
    presentation = (id, show)
  }

  func disconnectPresentation(id: UUID) {
    if presentation?.id == id { presentation = nil }
  }

  private func begin(
    completion: @escaping SiriMediaIntentHandler.Completion
  ) -> SiriMediaIntentHandler.PlaybackSelection {
    if handoff.request != nil {
      Self.log.info("Siri playback superseded by a newer Siri request")
    }
    let request = handoff.begin(
      completion: { completion(INPlayMediaIntentResponse(code: $0, userActivity: nil)) },
      replaced: { Self.log.info("Siri playback superseded by another playback request") },
      timedOut: { Self.log.error("Siri playback timed out") }
    )
    let showNowPlaying = presentation?.show
    return { [weak self, weak request] selection in
      guard let self, let request, handoff.request === request else { return }
      guard let selection else {
        handoff.finish(request)
        return
      }
      handoff.perform(request) { [weak self] request in
        await self?.play(selection, for: request, showNowPlaying: showNowPlaying)
      }
    }
  }

  private func play(
    _ selection: SiriMediaSelection,
    for request: Request,
    showNowPlaying: (() -> Void)?
  ) async {
    do {
      let identity = selection.identity
      let episode: PodcastEpisode?
      switch identity.kind {
      case .episode:
        episode = try await repo.podcastEpisode(Episode.ID(identity.id))
        guard let episode else {
          Self.log.notice("Siri episode not found: media=\(identity.id)")
          return
        }
        guard episode.feedURL.absoluteString == identity.feed,
          episode.episode.guid.rawValue == identity.guid,
          "\(episode.title) — \(episode.podcastTitle)" == selection.title
        else {
          Self.log.notice("Siri episode changed since cataloging: media=\(identity.id)")
          return
        }
      case .podcast:
        let series = try await repo.podcastSeries(Podcast.ID(identity.id))
        guard let series else {
          Self.log.notice("Siri podcast not found: media=\(identity.id)")
          return
        }
        guard series.podcast.feedURL.absoluteString == identity.feed,
          series.podcast.title == selection.title
        else {
          Self.log.notice("Siri podcast changed since cataloging: media=\(identity.id)")
          return
        }
        let unfinished = series.episodes.filter { $0.finishDate == nil }
        let chosen =
          unfinished.first { $0.id == sharedState.currentEpisodeID }
          ?? unfinished.sorted {
            if $0.pubDate != $1.pubDate { return $0.pubDate > $1.pubDate }
            return $0.id.rawValue < $1.id.rawValue
          }
          .first
        guard let chosen else {
          handoff.finish(request, .failureNoUnplayedContent)
          return
        }
        episode = try await repo.podcastEpisode(chosen.id)
      }
      guard handoff.isCurrent(request),
        playManager.playbackRequestRevision == request.revision
      else {
        Self.log.info("Siri playback superseded before loading: media=\(identity.id)")
        return
      }
      guard Container.shared.siriAuthorized()() else {
        Self.log.notice("Siri authorization revoked before loading: media=\(identity.id)")
        return
      }
      guard let episode else {
        Self.log.notice("Siri podcast episode not found: media=\(identity.id)")
        return
      }
      guard
        try await Container.shared.siriCatalogFile().read().generation
          == selection.catalogGeneration
      else {
        Self.log.debug("Siri library changed before playback: media=\(selection.identity.id)")
        return
      }
      guard handoff.isCurrent(request),
        playManager.playbackRequestRevision == request.revision
      else {
        Self.log.info("Siri playback superseded before playing: media=\(identity.id)")
        return
      }
      guard Container.shared.siriAuthorized()() else {
        Self.log.notice("Siri authorization revoked before playing: media=\(identity.id)")
        return
      }
      let outcome = try await handoff.play(episode, for: request)
      guard outcome == .ready else {
        Self.log.notice("Siri playback \(outcome): episode=\(episode.id)")
        return
      }
      guard handoff.isCurrent(request) else {
        Self.log.info("Siri playback superseded after loading: episode=\(episode.id)")
        return
      }
      let states = sharedState.$playbackStatus.stream()
      for await state in states {
        guard handoff.isCurrent(request),
          playManager.playbackRequestRevision == request.playbackID,
          sharedState.currentEpisodeID == episode.id
        else {
          Self.log.info("Siri playback superseded while starting: episode=\(episode.id)")
          return
        }
        if state.playing {
          guard await playManager.settledOnDeckID == episode.id,
            handoff.isCurrent(request),
            playManager.playbackRequestRevision == request.playbackID,
            sharedState.currentEpisodeID == episode.id
          else {
            Self.log.info("Siri playback superseded while settling: episode=\(episode.id)")
            return
          }
          showNowPlaying?()
          Self.log.info("Siri playback ready: episode=\(episode.id)")
          handoff.finish(request, .success)
          return
        }
        if state.stopped {
          Self.log.notice("Siri playback stopped before it started: episode=\(episode.id)")
          return
        }
      }
    } catch {
      Self.log.caughtError("Siri playback failed: media=\(selection.identity.id)", error)
    }
  }
}
