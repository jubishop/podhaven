// Copyright Justin Bishop, 2026

public import CoreMedia
public import FactoryKit
public import Foundation
import GRDB
import PodHavenKit
public import Tagged

extension Container {
  public var siriLibrary: Factory<SiriLibrary> {
    Factory(self) { SiriLibrary() }
  }
}

// Finds what Siri asks for in the database, by the same rules the extension applies to its catalog.
public struct SiriLibrary: Sendable {
  public enum Media: Hashable, Sendable {
    case podcast(Podcast.ID)
    case episode(Episode.ID)

    public var id: Int64 {
      switch self {
      case .podcast(let id): id.rawValue
      case .episode(let id): id.rawValue
      }
    }
  }

  public struct FoundPodcast: Sendable {
    public let id: Podcast.ID
    public let title: String
  }

  public struct FoundEpisode: Sendable {
    public let id: Episode.ID
    public let title: String
    public let podcast: FoundPodcast
    public let pubDate: Date
    public let duration: CMTime
  }

  // The best matches, which may be more than the ones listed.
  public struct Matches: Sendable {
    public let count: Int
    public let podcasts: [FoundPodcast]
    public let episodes: [FoundEpisode]
  }

  public enum Kind: Sendable {
    case any
    case podcast
    case episode
  }

  package static let listLimit = 25

  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.repo) private var repo

  fileprivate init() {}

  // MARK: - Matching

  public func matches(named spokenName: String, kind: Kind = .any) async throws -> Matches {
    let query = try SiriNameQuery(spokenName)
    guard let pattern = FTS5Pattern(matchingPhrase: query.name)
    else { return Matches(count: 0, podcasts: [], episodes: []) }
    return try await repo.db.read { db in
      let podcasts =
        kind == .episode
        ? []
        : try Self.ranked(
          Podcast.select(Podcast.Columns.id, Podcast.Columns.title)
            .filter(Self.titles(PodcastFTS.self, matching: pattern).contains(Podcast.Columns.id))
            .order(Podcast.Columns.id),
          by: query,
          db
        )
      let episodes =
        kind == .podcast
        ? []
        : try Self.ranked(
          Episode.select(Episode.Columns.id, Episode.Columns.title)
            .filter(Self.titles(EpisodeFTS.self, matching: pattern).contains(Episode.Columns.id))
            .order(Episode.Columns.pubDate.desc, Episode.Columns.id),
          by: query,
          db
        )
      let best = (podcasts + episodes).map(\.rank).min()
      let podcastIDs = podcasts.filter { $0.rank == best }.map { Podcast.ID($0.id) }
      let episodeIDs = episodes.filter { $0.rank == best }.map { Episode.ID($0.id) }
      let listedPodcastIDs = Array(podcastIDs.prefix(Self.listLimit))
      return Matches(
        count: podcastIDs.count + episodeIDs.count,
        podcasts: try Self.podcasts(db, listedPodcastIDs),
        episodes: try Self.episodes(
          db,
          Array(episodeIDs.prefix(Self.listLimit - listedPodcastIDs.count))
        )
      )
    }
  }

  // The title index narrows the library to a few titles, since ranking every one takes seconds.
  private static func titles<Index: TableRecord>(
    _ index: Index.Type,
    matching pattern: FTS5Pattern
  ) -> QueryInterfaceRequest<Index> {
    Index.filter(Column("title").match(pattern)).select(Column.rowID)
  }

  private static func ranked<Record>(
    _ request: QueryInterfaceRequest<Record>,
    by query: SiriNameQuery,
    _ db: Database
  ) throws -> [(id: Int64, rank: Int)] {
    var ranked: [(id: Int64, rank: Int)] = []
    let rows = try request.asRequest(of: Row.self).fetchCursor(db)
    while let row = try rows.next() {
      if let rank = query.rank(row["title"]) { ranked.append((row["id"], rank)) }
    }
    return ranked
  }

  // MARK: - Lookup

  public func podcasts(_ ids: [Podcast.ID]) async throws -> [FoundPodcast] {
    try await repo.db.read { try Self.podcasts($0, ids) }
  }

  public func episodes(_ ids: [Episode.ID]) async throws -> [FoundEpisode] {
    try await repo.db.read { try Self.episodes($0, ids) }
  }

  // What a request that names nothing means: the current or loading episode, or else the top of
  // Up Next.
  public func unnamedEpisode() async throws -> FoundEpisode? {
    if let currentID = await playManager.episodeIDToPlay,
      let current = try await episodes([currentID]).first
    {
      return current
    }
    guard let next = try await queue.nextEpisode else { return nil }
    return try await episodes([next.id]).first
  }

  public func newestUnfinishedEpisode(
    of podcastID: Podcast.ID,
    besides currentID: Episode.ID?
  ) async throws -> Episode.ID? {
    try await repo.db.read { db in
      try Episode
        .select(Episode.Columns.id, as: Episode.ID.self)
        .filter(Episode.Columns.podcastId == podcastID && Episode.unfinished)
        .filter(Episode.Columns.id != currentID)
        .order(Episode.Columns.pubDate.desc, Episode.Columns.id)
        .fetchOne(db)
    }
  }

  private static func podcasts(_ db: Database, _ ids: [Podcast.ID]) throws -> [FoundPodcast] {
    let rows =
      try Podcast
      .select(Podcast.Columns.id, Podcast.Columns.title)
      .filter(ids.contains(Podcast.Columns.id))
      .asRequest(of: Row.self)
      .fetchAll(db)
    let found = Dictionary(
      uniqueKeysWithValues: rows.map { row -> (Podcast.ID, FoundPodcast) in
        let id: Podcast.ID = row[Podcast.Columns.id]
        return (id, FoundPodcast(id: id, title: row[Podcast.Columns.title]))
      }
    )
    return ids.compactMap { found[$0] }
  }

  private static func episodes(_ db: Database, _ ids: [Episode.ID]) throws -> [FoundEpisode] {
    let rows =
      try Episode
      .select(
        Episode.Columns.id,
        Episode.Columns.podcastId,
        Episode.Columns.title,
        Episode.Columns.pubDate,
        Episode.Columns.duration
      )
      .filter(ids.contains(Episode.Columns.id))
      .asRequest(of: Row.self)
      .fetchAll(db)
    let podcastIDs = Set(rows.map { row -> Podcast.ID in row[Episode.Columns.podcastId] })
    let podcasts = try podcasts(db, Array(podcastIDs))
    var found: [Episode.ID: FoundEpisode] = [:]
    for row in rows {
      let id: Episode.ID = row[Episode.Columns.id]
      let podcastID: Podcast.ID = row[Episode.Columns.podcastId]
      guard let podcast = podcasts.first(where: { $0.id == podcastID }) else { continue }
      found[id] = FoundEpisode(
        id: id,
        title: row[Episode.Columns.title],
        podcast: podcast,
        pubDate: row[Episode.Columns.pubDate],
        duration: row[Episode.Columns.duration]
      )
    }
    return ids.compactMap { found[$0] }
  }
}
