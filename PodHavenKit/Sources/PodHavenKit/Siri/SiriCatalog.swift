// Copyright Justin Bishop, 2026

public import Foundation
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
