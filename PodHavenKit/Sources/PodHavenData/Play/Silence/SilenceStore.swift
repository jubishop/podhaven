// Copyright Justin Bishop, 2026

public import FactoryKit
import Foundation
public import GRDB
import PodHavenKit
import Tagged

extension Container {
  public var silenceStore: Factory<SilenceStore> {
    Factory(self) { SilenceStore(reader: self.appDB().reader, writer: self.appDB().writer) }
      .scope(.cached)
  }
}

struct SilenceCandidate: FetchableRecord, Equatable, Sendable {
  let episodeID: Episode.ID
  let filename: String
  let podcastMode: SilenceMode?
  let queueOrder: Int?

  init(row: Row) {
    episodeID = row[Episode.Columns.id]
    filename = row[Episode.Columns.cachedFilename]
    queueOrder = row[Episode.Columns.queueOrder]
    podcastMode = row.scopes["podcast"]?[Podcast.Columns.silenceMode]
  }
}

public struct SilenceStore: Sendable {
  private let reader: AppDB.Reader
  private let writer: AppDB.Writer

  fileprivate init(reader: AppDB.Reader, writer: AppDB.Writer) {
    self.reader = reader
    self.writer = writer
  }

  public func observeContent(for filename: String) -> AsyncValueObservation<CachedAudioContent?> {
    reader.observe { db in try CachedAudioContent.fetchOne(db, key: filename) }
  }

  package func pruneOrphans() async throws {
    let candidates = try await reader.read { db in
      try Self.obsoleteFilenames(
        among: CachedAudioContent.select(Column("filename")).asRequest(of: String.self)
          .fetchAll(db),
        in: db
      )
    }
    guard !candidates.isEmpty else { return }
    // A download can install a candidate's file after the read.
    try await writer.write { db in
      let obsolete = try Self.obsoleteFilenames(among: candidates, in: db)
      try CachedAudioContent.filter(obsolete.contains(Column("filename"))).deleteAll(db)
    }
  }

  private static func obsoleteFilenames(
    among filenames: [String],
    in db: Database
  ) throws -> [String] {
    let referenced = Set(
      try Episode.select(Episode.Columns.cachedFilename)
        .filter(Episode.Columns.cachedFilename != nil).asRequest(of: String.self).fetchAll(db)
    )
    return filenames.filter { filename in
      !referenced.contains(filename)
        || !Container.shared.fileManager()
          .fileExists(
            at: CachedURL(filename: filename).rawValue
          )
    }
  }

  func candidates() -> AsyncValueObservation<[SilenceCandidate]> {
    reader.observe { db in
      try Episode.select(
        Episode.Columns.id,
        Episode.Columns.cachedFilename,
        Episode.Columns.queueOrder
      )
      .filter(Episode.Columns.cachedFilename != nil)
      .including(required: Episode.podcast.select(Podcast.Columns.silenceMode))
      .asRequest(of: SilenceCandidate.self)
      .fetchAll(db)
    }
  }

  public func content(for filename: String) async throws -> CachedAudioContent? {
    let (saved, available) = try await reader.read { db in
      (
        try CachedAudioContent.fetchOne(db, key: filename),
        try Episode.filter(Episode.Columns.cachedFilename == filename).fetchCount(db) > 0
          && Container.shared.fileManager()
            .fileExists(at: CachedURL(filename: filename).rawValue)
      )
    }
    if available, let saved, saved.detectorVersion == SilenceMap.detectorVersion { return saved }
    if !available, saved == nil { return nil }
    return try await writer.write { db in
      let url = CachedURL(filename: filename)
      guard Container.shared.fileManager().fileExists(at: url.rawValue),
        try Episode.filter(Episode.Columns.cachedFilename == filename).fetchCount(db) > 0
      else {
        try CachedAudioContent.deleteOne(db, key: filename)
        return nil
      }
      if var content = try CachedAudioContent.fetchOne(db, key: filename) {
        if content.detectorVersion != SilenceMap.detectorVersion {
          content.analysis = nil
          content.detectorVersion = SilenceMap.detectorVersion
          content.failureCount = 0
          try content.update(db)
        }
        return content
      }
      let content = CachedAudioContent(
        filename: filename,
        generation: UUID().uuidString,
        detectorVersion: SilenceMap.detectorVersion
      )
      try content.insert(db)
      return content
    }
  }

  public func isCurrent(_ content: CachedAudioContent) async throws -> Bool {
    try await reader.read { db in
      try CachedAudioContent.fetchOne(db, key: content.filename)?.generation == content.generation
        && Container.shared.fileManager()
          .fileExists(
            at: CachedURL(filename: content.filename).rawValue
          )
    }
  }

  @discardableResult
  public func publish(_ map: SilenceMap, for content: CachedAudioContent) async throws -> Bool {
    guard content.detectorVersion == SilenceMap.detectorVersion else { return false }
    guard map.isValid else { throw SilenceAnalysisError.invalidAudio }
    let encoded = try JSONEncoder().encode(map)
    guard encoded.count <= 8_000_000 else { throw SilenceAnalysisError.tooManyIntervals }
    return try await writer.write { db in
      guard
        Container.shared.fileManager()
          .fileExists(
            at: CachedURL(filename: content.filename).rawValue
          )
      else { return false }
      return try CachedAudioContent.filter(Column("filename") == content.filename)
        .filter(Column("generation") == content.generation)
        .filter(Column("detectorVersion") == SilenceMap.detectorVersion)
        .updateAll(
          db,
          Column("analysis").set(to: encoded),
          Column("detectorVersion").set(to: SilenceMap.detectorVersion),
          Column("failureCount").set(to: 0)
        ) > 0
    }
  }

  package func recordFailure(for content: CachedAudioContent) async throws {
    guard content.detectorVersion == SilenceMap.detectorVersion else { return }
    try await writer.write { db in
      try CachedAudioContent.filter(Column("filename") == content.filename)
        .filter(Column("generation") == content.generation)
        .filter(Column("detectorVersion") == SilenceMap.detectorVersion)
        .updateAll(
          db,
          Column("failureCount").set(to: Column("failureCount") + 1),
          Column("detectorVersion").set(to: SilenceMap.detectorVersion)
        )
    }
  }
}
