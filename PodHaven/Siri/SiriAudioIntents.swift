// Copyright Justin Bishop, 2026

import AppIntents
import CoreMedia
import FactoryKit
import Foundation
import Logging
import MediaIntents
import PodHavenData
import PodHavenKit
import Tagged

// Siri needs both halves of this group: `AudioSearchQuery` finds what someone named, and
// `PlayAudioIntent` plays it. The build doesn't notice when either is missing.

// MARK: - Entities

@AppEntity(schema: .audio.podcastShow)
struct PodcastShowEntity: IndexedEntity {
  static let defaultQuery = PodcastShowQuery()

  let id: Int
  var title: String
  var showDescription: String?

  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }

  init(_ podcast: SiriLibrary.FoundPodcast) {
    id = Int(podcast.id.rawValue)
    title = podcast.title
    showDescription = nil
  }
}

@AppEntity(schema: .audio.podcastEpisode)
struct PodcastEpisodeEntity: IndexedEntity {
  static let defaultQuery = PodcastEpisodeQuery()

  let id: Int
  var title: String
  var showName: String?
  var show: PodcastShowEntity?
  var releaseDate: Date?
  var duration: Double?

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(title)", subtitle: "\(showName ?? "")")
  }

  init(_ episode: SiriLibrary.FoundEpisode) {
    id = Int(episode.id.rawValue)
    title = episode.title
    showName = episode.podcast.title
    show = PodcastShowEntity(episode.podcast)
    releaseDate = episode.pubDate
    duration = episode.duration.seconds > 0 ? episode.duration.seconds : nil
  }
}

@UnionValue
enum PlayableAudio {
  case podcast(PodcastShowEntity)
  case episode(PodcastEpisodeEntity)
}

@AppEntity(schema: .audio.warmupAudioQueueResult)
struct WarmedAudioQueue: TransientAppEntity {
  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "Audio Queue") }

  init() {}
}

@AppEnum(schema: .audio.playbackAttributes)
enum AudioPlaybackAttribute: String {
  case shuffle
  case `repeat`

  static let caseDisplayRepresentations: [AudioPlaybackAttribute: DisplayRepresentation] = [
    .shuffle: "Shuffle", .repeat: "Repeat",
  ]
}

@AppEnum(schema: .audio.queueInsertionLocation)
enum AudioQueueLocation: String {
  case next
  case tail

  static let caseDisplayRepresentations: [AudioQueueLocation: DisplayRepresentation] = [
    .next: "Next", .tail: "Last",
  ]
}

// MARK: - Queries

struct PodcastShowQuery: EntityStringQuery {
  func entities(for identifiers: [Int]) async throws -> [PodcastShowEntity] {
    try await Container.shared.siriLibrary()
      .podcasts(identifiers.map { Podcast.ID(Int64($0)) })
      .map(PodcastShowEntity.init)
  }

  func entities(matching string: String) async throws -> [PodcastShowEntity] {
    try await Container.shared.siriLibrary()
      .matches(named: string, kind: .podcast)
      .podcasts.map(PodcastShowEntity.init)
  }
}

struct PodcastEpisodeQuery: EntityStringQuery {
  func entities(for identifiers: [Int]) async throws -> [PodcastEpisodeEntity] {
    try await Container.shared.siriLibrary()
      .episodes(identifiers.map { Episode.ID(Int64($0)) })
      .map(PodcastEpisodeEntity.init)
  }

  func entities(matching string: String) async throws -> [PodcastEpisodeEntity] {
    try await Container.shared.siriLibrary()
      .matches(named: string, kind: .episode)
      .episodes.map(PodcastEpisodeEntity.init)
  }
}

struct AudioSearchQuery: IntentValueQuery {
  private static let log = Log.as(LogSubsystem.Siri.audioIntents)

  func values(for input: AudioSearch) async throws -> [PlayableAudio] {
    let diagnostics = Container.shared.siriRequestDiagnostics()
    let id = await diagnostics.beginSearch()
    let library = Container.shared.siriLibrary()
    do {
      switch input.criteria {
      case .searchQuery(let name):
        let matches = try await library.matches(named: name)
        diagnostics.searched(id, matches: matches.count)
        if matches.count == 0 { diagnostics.finish(id, .noMatch) }
        return matches.podcasts.map { .podcast(PodcastShowEntity($0)) }
          + matches.episodes.map { .episode(PodcastEpisodeEntity($0)) }
      case .unspecified:
        let episode = try await library.unnamedEpisode()
        diagnostics.searched(id, matches: episode == nil ? 0 : 1)
        guard let episode else { throw PlayAudioFailure.nothingToPlay }
        return [.episode(PodcastEpisodeEntity(episode))]
      case .url:
        diagnostics.finish(id, .unsupported)
        return []
      @unknown default:
        diagnostics.finish(id, .unsupported)
        return []
      }
    } catch SiriMediaFailure.needsName {
      diagnostics.finish(id, .needsName)
      return []
    } catch PlayAudioFailure.nothingToPlay {
      diagnostics.finish(id, .nothingToPlay)
      throw PlayAudioFailure.nothingToPlay
    } catch {
      Self.log.caughtError("Siri audio search failed", error)
      diagnostics.finish(id, .failed)
      throw error
    }
  }
}

// MARK: - Playback

@AppIntent(schema: .audio.playAudio)
struct PlayAudioIntent: AudioPlaybackIntent {
  // Plays on a locked phone, like the widget and the lock-screen controls.
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  var audioEntity: PlayableAudio

  @Parameter(default: [])
  var playbackAttributes: Set<AudioPlaybackAttribute>

  var warmupAudioQueueResult: WarmedAudioQueue?
  var queueLocation: AudioQueueLocation?

  func perform() async throws -> some IntentResult {
    let media: SiriLibrary.Media =
      switch audioEntity {
      case .podcast(let podcast): .podcast(Podcast.ID(Int64(podcast.id)))
      case .episode(let episode): .episode(Episode.ID(Int64(episode.id)))
      }
    let location: SiriRequestRecord.QueueLocation =
      switch queueLocation {
      case nil: .now
      case .next: .next
      case .tail: .last
      }
    guard playbackAttributes.isEmpty else {
      let diagnostics = Container.shared.siriRequestDiagnostics()
      let id = await diagnostics.beginPlayback(.appIntents, queue: location)
      diagnostics.finish(id, .unsupported)
      throw PlayAudioFailure.unsupported
    }
    let playback = await Container.shared.siriPlayback()
    let outcome =
      location == .now
      ? await playback.play(media) : await playback.queue(media, at: location)
    if let failure = PlayAudioFailure(outcome) { throw failure }
    return .result()
  }
}

enum PlayAudioFailure: Error, CustomLocalizedStringResourceConvertible {
  case missing
  case noUnplayedEpisode
  case nothingToPlay
  case stoppedAfterEpisode
  case unsupported
  case unavailable

  init?(_ outcome: SiriRequestOutcome) {
    switch outcome {
    // A newer request took over, so there is nothing to tell anyone.
    case .played, .queued, .superseded: return nil
    case .missing: self = .missing
    case .noUnplayedEpisode: self = .noUnplayedEpisode
    case .nothingToPlay: self = .nothingToPlay
    case .stoppedAfterEpisode: self = .stoppedAfterEpisode
    case .unsupported: self = .unsupported
    default: self = .unavailable
    }
  }

  var localizedStringResource: LocalizedStringResource {
    switch self {
    case .missing: "PodHaven couldn’t find that in your library."
    case .noUnplayedEpisode: "There are no unplayed episodes of that podcast."
    case .nothingToPlay: "There’s nothing to play, because Up Next is empty."
    case .stoppedAfterEpisode: "PodHaven stopped, because Stop After This Episode was on."
    case .unsupported: "PodHaven can’t shuffle or repeat episodes."
    case .unavailable: "PodHaven couldn’t play that."
    }
  }
}
