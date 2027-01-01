// Copyright Justin Bishop, 2026

#if os(iOS)
public import Foundation
public import Intents
import Logging

public struct SiriMediaIdentity: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable { case podcast, episode }
  public let kind: Kind
  public let id: Int64
  public let feed: String
  public let guid: String?

  public var identifier: String {
    get throws { "podhaven-media:" + (try JSONEncoder().encode(self)).base64EncodedString() }
  }

  public init(kind: Kind, id: Int64, feed: String, guid: String? = nil) {
    self.kind = kind
    self.id = id
    self.feed = feed
    self.guid = guid
  }

  public init(identifier: String) throws {
    let prefix = "podhaven-media:"
    guard identifier.hasPrefix(prefix),
      let data = Data(base64Encoded: String(identifier.dropFirst(prefix.count)))
    else { throw SiriMediaFailure.noMatch }
    self = try JSONDecoder().decode(Self.self, from: data)
  }
}

public enum SiriMediaFailure: Error {
  case unavailable, unsupported, noMatch, needsName, ambiguous, unauthorized
}

public struct SiriMediaSelection: Sendable {
  public let identity: SiriMediaIdentity
  public let title: String
  public let catalogGeneration: UUID
}

public struct SiriCatalog: Codable, Sendable {
  public struct Entry: Equatable, Sendable {
    public let identity: SiriMediaIdentity
    public let title: String
    public let podcastTitle: String?

    public var displayTitle: String {
      if let podcastTitle { return "\(title) — \(podcastTitle)" }
      return title
    }

    public func mediaItem() throws -> INMediaItem {
      INMediaItem(
        identifier: try identity.identifier,
        title: displayTitle,
        type: identity.kind == .episode ? .podcastEpisode : .podcastShow,
        artwork: nil
      )
    }
  }

  public struct Podcast: Codable, Equatable, Sendable {
    public let id: Int64
    public let feed: String
    public let title: String
    public let episodes: [Episode]

    public init(id: Int64, feed: String, title: String, episodes: [Episode]) {
      self.id = id
      self.feed = feed
      self.title = title
      self.episodes = episodes
    }

    public var entry: Entry {
      Entry(
        identity: SiriMediaIdentity(kind: .podcast, id: id, feed: feed),
        title: title,
        podcastTitle: nil
      )
    }

    public var entries: [Entry] { [entry] + episodes.map(entry(for:)) }

    public func entry(for episode: Episode) -> Entry {
      Entry(
        identity: SiriMediaIdentity(kind: .episode, id: episode.id, feed: feed, guid: episode.guid),
        title: episode.title,
        podcastTitle: title
      )
    }
  }

  // Positional fields keep large libraries within the reader's byte limit.
  public struct Episode: Codable, Equatable, Sendable {
    public let id: Int64
    public let guid: String
    public let title: String

    public init(id: Int64, guid: String, title: String) {
      self.id = id
      self.guid = guid
      self.title = title
    }

    public init(from decoder: any Decoder) throws {
      var container = try decoder.unkeyedContainer()
      id = try container.decode(Int64.self)
      guid = try container.decode(String.self)
      title = try container.decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
      var container = encoder.unkeyedContainer()
      try container.encode(id)
      try container.encode(guid)
      try container.encode(title)
    }

    // Encoded size as one of several array elements, before any escapes.
    public var estimatedEncodedBytes: Int {
      #"[,"",""],"#.utf8.count + String(id).utf8.count + guid.utf8.count + title.utf8.count
    }
  }

  // The library revision, applied migrations, and publication policy a catalog reflects.
  public struct Source: Codable, Equatable, Sendable {
    public let revision: Int64
    // Present only when finish state chose which episodes to omit.
    public let finishRevision: Int64?
    public let migrations: Int
    public let policy: Int

    public init(revision: Int64, finishRevision: Int64?, migrations: Int, policy: Int) {
      self.revision = revision
      self.finishRevision = finishRevision
      self.migrations = migrations
      self.policy = policy
    }
  }

  public static let currentSchemaVersion = 2
  public let schemaVersion: Int
  public let generation: UUID
  public let source: Source?
  public let podcasts: [Podcast]

  public init(podcasts: [Podcast], source: Source? = nil) {
    schemaVersion = Self.currentSchemaVersion
    generation = UUID()
    self.source = source
    self.podcasts = podcasts
  }

  public static func normalize(_ name: String) -> String {
    if name.utf8.allSatisfy({ $0 < 128 }) {
      var bytes: [UInt8] = []
      bytes.reserveCapacity(name.utf8.count)
      var separator = false
      for byte in name.utf8 {
        let lowered = (65...90).contains(byte) ? byte + 32 : byte
        if (97...122).contains(lowered) || (48...57).contains(lowered) {
          if separator && !bytes.isEmpty { bytes.append(32) }
          bytes.append(lowered)
          separator = false
        } else {
          separator = true
        }
      }
      return String(decoding: bytes, as: UTF8.self)
    }
    let folded = name.folding(
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
      locale: Locale(identifier: "en_US_POSIX")
    )
    var result = String.UnicodeScalarView()
    var separator = false
    for scalar in folded.unicodeScalars {
      if CharacterSet.alphanumerics.contains(scalar) {
        if separator && !result.isEmpty { result.append(" ") }
        result.append(scalar)
        separator = false
      } else {
        separator = true
      }
    }
    return String(result)
  }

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

// How every Siri route matches a spoken name to a title: the lowest rank wins.
public struct SiriNameQuery: Sendable {
  public let name: String
  private let prefix: String
  private let phrase: String

  public init(_ spokenName: String) throws {
    name = SiriCatalog.normalize(spokenName)
    guard !name.isEmpty else { throw SiriMediaFailure.needsName }
    prefix = name + " "
    phrase = " " + name + " "
  }

  public func rank(_ title: String) -> Int? {
    let title = SiriCatalog.normalize(title)
    if title == name { return 0 }
    if title.hasPrefix(prefix) { return 1 }
    if (" " + title + " ").contains(phrase) { return 2 }
    return nil
  }
}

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

public protocol SiriCatalogReadHandle {
  func read(upToCount count: Int) throws -> Data?
  func close() throws
}

extension FileHandle: SiriCatalogReadHandle {}

public enum SiriAppGroupFile: String {
  case catalog = "siri-media.json"
  case appResolutions = "siri-app-resolutions.json"
  case extensionResolutions = "siri-extension-resolutions.json"

  public var url: URL? {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "AppGroupID") as? String,
      let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    else { return nil }
    return container.appendingPathComponent(rawValue)
  }
}

public struct SiriCatalogFile: Sendable {
  public let url: URL
  private let openForReading: @Sendable (URL) async throws -> any SiriCatalogReadHandle
  private let replaceContents: @Sendable (Data, URL) throws -> Void
  private let stageContents: @Sendable (Data, URL) async throws -> Void
  public static let maximumBytes = 32 * 1024 * 1024
  private static let log = Log.as(LogSubsystem.Siri.catalogFile)

  // Staging writes through `replaceContents` unless `stageContents` replaces it.
  public init(
    url: URL,
    openForReading: @escaping @Sendable (URL) async throws -> any SiriCatalogReadHandle = {
      try FileHandle(forReadingFrom: $0)
    },
    replaceContents: @escaping @Sendable (Data, URL) throws -> Void = {
      try $0.write(to: $1, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    },
    stageContents: (@Sendable (Data, URL) async throws -> Void)? = nil
  ) {
    self.url = url
    self.openForReading = openForReading
    self.replaceContents = replaceContents
    self.stageContents = stageContents ?? { try replaceContents($0, $1) }
  }

  @concurrent public func read() async throws -> SiriCatalog {
    let operation = SiriResolutionOperation.current
    operation?.begin(.read)
    let handle = try await openForReading(url)
    let data: Data?
    do {
      data = try handle.read(upToCount: Self.maximumBytes + 1)
    } catch {
      do { try handle.close() } catch {
        Self.log.caughtError("Could not close Siri catalog after read failure", error)
      }
      throw error
    }
    try handle.close()
    operation?.readBytes(data?.count ?? 0)
    guard let data, data.count <= Self.maximumBytes else { throw SiriMediaFailure.unavailable }
    operation?.begin(.decode)
    let catalog = try JSONDecoder().decode(SiriCatalog.self, from: data)
    guard catalog.schemaVersion == SiriCatalog.currentSchemaVersion else {
      throw SiriMediaFailure.unavailable
    }
    operation?.decoded(catalog)
    return catalog
  }

  public static func encode(_ catalog: SiriCatalog) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    return try encoder.encode(catalog)
  }

  public func write(_ catalog: SiriCatalog) throws {
    try write(Self.encode(catalog))
  }

  public func invalidate() throws {
    try write(Data())
  }

  public func write(_ data: Data) throws {
    try write(data, to: url)
  }

  // Writes a replacement that `installStaged()` later swaps in atomically.
  public func stage(_ data: Data) async throws {
    try createDirectory(containing: stagedURL)
    try await stageContents(data, stagedURL)
  }

  public func installStaged() throws {
    _ = try FileManager.default.replaceItemAt(
      url,
      withItemAt: stagedURL,
      options: .usingNewMetadataOnly
    )
  }

  public func removeStaged() throws {
    try remove(stagedURL)
  }

  // Readers find no catalog until `restoreAside()` or a write replaces it.
  public func setAside() throws {
    do {
      _ = try FileManager.default.replaceItemAt(
        asideURL,
        withItemAt: url,
        options: .usingNewMetadataOnly
      )
    } catch {
      guard ErrorKit.isMissingFile(error) else { throw error }
    }
  }

  public func asideData() throws -> Data? {
    do {
      return try Data(contentsOf: asideURL)
    } catch {
      guard ErrorKit.isMissingFile(error) else { throw error }
      return nil
    }
  }

  public func restoreAside() throws {
    _ = try FileManager.default.replaceItemAt(
      url,
      withItemAt: asideURL,
      options: .usingNewMetadataOnly
    )
  }

  public func removeAside() throws {
    try remove(asideURL)
  }

  private var asideURL: URL { url.appendingPathExtension("launch") }
  private var stagedURL: URL { url.appendingPathExtension("staged") }

  private func write(_ data: Data, to destination: URL) throws {
    try createDirectory(containing: destination)
    try replaceContents(data, destination)
  }

  private func createDirectory(containing item: URL) throws {
    try FileManager.default.createDirectory(
      at: item.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
  }

  private func remove(_ item: URL) throws {
    do {
      try FileManager.default.removeItem(at: item)
    } catch {
      guard ErrorKit.isMissingFile(error) else { throw error }
    }
  }
}
#endif
