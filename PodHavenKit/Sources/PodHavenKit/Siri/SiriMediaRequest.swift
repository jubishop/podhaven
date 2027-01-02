// Copyright Justin Bishop, 2027

// macOS has no media intents, so what reads or builds them is apart from the catalog.
#if os(iOS)
import Foundation
public import Intents

struct SiriMediaRequest: Sendable {
  let identifier: String?
  let selectedTitle: String?
  let name: String
  let album: String
  let mediaType: INMediaItemType

  init(_ intent: INPlayMediaIntent) throws {
    guard Self.unsupportedOptions(intent).isEmpty else { throw SiriMediaFailure.unsupported }
    let selected = intent.mediaItems?.first ?? intent.mediaContainer
    identifier = selected?.identifier ?? intent.mediaSearch?.mediaIdentifier
    selectedTitle = selected?.title
    name = intent.mediaSearch?.mediaName ?? selected?.title ?? ""
    album = intent.mediaSearch?.albumName ?? ""
    mediaType = intent.mediaSearch?.mediaType ?? selected?.type ?? .unknown
  }

  // Enumerated options give raw values and others only presence, so no request text leaks.
  static func unsupportedOptions(_ intent: INPlayMediaIntent) -> [String] {
    var options: [String] = []
    if let count = intent.mediaItems?.count, count > 1 { options.append("mediaItems=\(count)") }
    if intent.playShuffled == true { options.append("playShuffled") }
    if ![.unknown, .none].contains(intent.playbackRepeatMode) {
      options.append("playbackRepeatMode=\(intent.playbackRepeatMode.rawValue)")
    }
    if ![.unknown, .now].contains(intent.playbackQueueLocation) {
      options.append("playbackQueueLocation=\(intent.playbackQueueLocation.rawValue)")
    }
    if intent.playbackSpeed != nil { options.append("playbackSpeed") }
    if intent.resumePlayback == false { options.append("resumePlayback=false") }
    if intent.mediaContainer != nil, intent.mediaItems?.isEmpty == false {
      options.append("mediaContainer")
    }
    guard let search = intent.mediaSearch else { return options }
    if search.artistName != nil { options.append("artistName") }
    if search.genreNames?.isEmpty == false { options.append("genreNames") }
    if search.moodNames?.isEmpty == false { options.append("moodNames") }
    if search.releaseDate != nil { options.append("releaseDate") }
    if ![.unknown, .my].contains(search.reference) {
      options.append("reference=\(search.reference.rawValue)")
    }
    if search.sortOrder != .unknown { options.append("sortOrder=\(search.sortOrder.rawValue)") }
    return options
  }
}

extension SiriCatalog {
  public func matches(_ intent: INPlayMediaIntent) throws -> [Entry] {
    try matches(SiriMediaRequest(intent))
  }

  func matches(_ request: SiriMediaRequest) throws -> [Entry] {
    guard schemaVersion == Self.currentSchemaVersion else { throw SiriMediaFailure.unavailable }
    if let identifier = request.identifier {
      let identity = try SiriMediaIdentity(identifier: identifier)
      guard
        let entry = podcasts.lazy.filter({ $0.feed == identity.feed }).flatMap(\.entries)
          .first(where: { $0.identity == identity })
      else { throw SiriMediaFailure.noMatch }
      if let title = request.selectedTitle, title != entry.displayTitle {
        throw SiriMediaFailure.noMatch
      }
      return [entry]
    }
    let query = try SiriNameQuery(request.name)
    let mediaType = request.mediaType
    guard [.unknown, .podcastShow, .podcastEpisode].contains(mediaType) else {
      throw SiriMediaFailure.unsupported
    }
    let podcastName = Self.normalize(request.album)
    var ranked: [(Entry, Int)] = []
    for podcast in podcasts {
      if !podcastName.isEmpty {
        guard Self.normalize(podcast.title) == podcastName else { continue }
      } else if mediaType != .podcastEpisode, let rank = query.rank(podcast.title) {
        ranked.append((podcast.entry, rank))
      }
      guard mediaType != .podcastShow else { continue }
      for episode in podcast.episodes {
        if let rank = query.rank(episode.title) {
          ranked.append((podcast.entry(for: episode), rank))
        }
      }
    }
    guard let rank = ranked.map(\.1).min() else { throw SiriMediaFailure.noMatch }
    return ranked.filter { $0.1 == rank }.map(\.0)
      .sorted {
        if $0.identity.kind != $1.identity.kind {
          return $0.identity.kind.rawValue < $1.identity.kind.rawValue
        }
        return $0.identity.id < $1.identity.id
      }
  }
}

extension SiriCatalog.Entry {
  public func mediaItem() throws -> INMediaItem {
    INMediaItem(
      identifier: try identity.identifier,
      title: displayTitle,
      type: identity.kind == .episode ? .podcastEpisode : .podcastShow,
      artwork: nil
    )
  }
}

extension SiriResolutionOperation {
  public convenience init(
    mode: String,
    intent: INPlayMediaIntent,
    report: @escaping @Sendable (Summary) -> Void
  ) {
    let selected = intent.mediaItems?.first ?? intent.mediaContainer
    self.init(
      mode: mode,
      requestMode: (selected?.identifier ?? intent.mediaSearch?.mediaIdentifier) == nil
        ? "name" : "identifier",
      mediaType: (intent.mediaSearch?.mediaType ?? selected?.type ?? .unknown).rawValue,
      unsupportedOptions: SiriMediaRequest.unsupportedOptions(intent),
      report: report
    )
  }
}
#endif
