// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import Logging
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Tagged
import Testing

#if os(iOS)
import Intents
#endif

@Suite("of Siri catalog publication", .container)
struct SiriCatalogPublisherTests {
  @Test("background database commits publish inserts, renames, deletion, and rollback")
  func databaseFreshness() async throws {
    let db = Container.shared.appDB()
    let file = Container.shared.siriCatalogFile()
    db.startSiriCatalog(file)
    try await db.siriCatalogPublished()
    #expect(try await file.read().podcasts.isEmpty)
    let series = try await Container.shared.repo()
      .insertSeries(
        UnsavedPodcastSeries(
          unsavedPodcast: try Create.unsavedPodcast(title: "Show"),
          unsavedEpisodes: [try Create.unsavedEpisode(title: "Episode")]
        )
      )
    try await db.siriCatalogPublished()
    #expect(try await file.read().podcasts.flatMap(\.entries).map(\.title) == ["Show", "Episode"])
    try await db.writer.write { db in
      try Podcast.withID(series.podcast.id).updateAll(db, Podcast.Columns.title.set(to: "New show"))
    }
    try await db.siriCatalogPublished()
    #expect(
      try await file.read().podcasts.flatMap(\.entries).map(\.displayTitle) == [
        "New show", "Episode — New show",
      ]
    )
    do {
      try await db.writer.write { db in
        try Podcast.withID(series.podcast.id).deleteAll(db)
        throw URLError(.cancelled)
      }
    } catch {}
    #expect(try await file.read().podcasts.flatMap(\.entries).count == 2)
    try await Container.shared.repo().deleteStoredPodcasts([series.podcast.id])
    try await db.siriCatalogPublished()
    #expect(try await file.read().podcasts.isEmpty)
  }

  @Test("a commit publication holds a background task until it finishes")
  func backgroundTask() async throws {
    let events = ThreadSafe<[String]>([])
    let storage = FakeSiriCatalogStorage()
    defer { storage.release() }
    let file = storage.catalogFile(at: Container.shared.siriCatalogFile().url)
    let database = Container.shared.appDB().unsafeTestDB
    let publisher = SiriCatalogPublisher(
      file: file,
      reader: database,
      startBackgroundTask: { name in
        events { $0.append("began \(name)") }
        return { events { $0.append("ended \(name)") } }
      }
    )
    try await database.writeWithoutTransaction { publisher.observe($0) }
    try await database.write { db in try Create.unsavedPodcast(title: "Show").insert(db) }
    try await storage.catalogWriteHeld.wait()
    #expect(events() == ["began siriCatalogPublication"])

    storage.release()
    try await publisher.published()

    #expect(try await file.read().podcasts.map(\.title) == ["Show"])
    #expect(events() == ["began siriCatalogPublication", "ended siriCatalogPublication"])
  }

  @Test("the library revisions change exactly when a statement can change the catalog")
  func libraryRevision() async throws {
    let publisher = SiriCatalogPublisher(
      file: Container.shared.siriCatalogFile(),
      reader: Container.shared.appDB().unsafeTestDB
    )
    let series = try await Container.shared.repo()
      .insertSeries(
        UnsavedPodcastSeries(
          unsavedPodcast: try Create.unsavedPodcast(),
          unsavedEpisodes: [try Create.unsavedEpisode()]
        )
      )
    try await Container.shared.appDB().unsafeTestDB
      .write { db in
        func changes(
          _ revision: String = "revision",
          _ statement: () throws -> Void
        ) throws -> Bool {
          let query = "SELECT \(revision) FROM siriCatalogRevision"
          let before = try Int64.fetchOne(db, sql: query)
          try statement()
          return try Int64.fetchOne(db, sql: query) != before
        }
        for table in ["podcast", "episode"] {
          for column in try db.columns(in: table).map(\.name) {
            let update = "UPDATE \(table) SET \(column) = \(column)"
            #expect(
              try changes { try db.execute(sql: update) }
                == publisher.observes(
                  eventsOfKind: .update(tableName: table, columnNames: [column])
                ),
              "\(table).\(column)"
            )
            #expect(
              try changes("finishRevision") { try db.execute(sql: update) }
                == (table == "episode" && column == "finishDate"),
              "\(table).\(column) finish"
            )
          }
        }
        #expect(try changes { try Create.unsavedPodcast().insert(db) })
        #expect(
          try changes { try Create.unsavedEpisode(podcastId: series.podcast.id).insert(db) }
        )
        #expect(try changes { try Episode.withID(series.episodes[0].id).deleteAll(db) })
        #expect(try changes { try Podcast.withID(series.podcast.id).deleteAll(db) })
      }
  }

  @Test("catalog publication does not read transcript or description payloads")
  func narrowPublication() async throws {
    let series = try await Container.shared.repo()
      .insertSeries(
        UnsavedPodcastSeries(
          unsavedPodcast: try Create.unsavedPodcast(title: "Named show"),
          unsavedEpisodes: [try Create.unsavedEpisode(title: "Named episode")]
        )
      )
    let episode = PodcastEpisode(podcast: series.podcast, episode: series.episodes[0])
    let file = Container.shared.siriCatalogFile()
    let database = Container.shared.appDB().unsafeTestDB
    let publisher = SiriCatalogPublisher(file: file, reader: database)
    let queries = ThreadSafe<[String]>([])
    try await database.writeWithoutTransaction { db in
      db.trace { event in
        if case .statement(let statement) = event {
          queries { $0.append(statement.sql) }
        }
      }
      publisher.observe(db)
      publisher.launch(db, openDuration: nil) {}
    }
    try await publisher.published()
    try await database.writeWithoutTransaction { db in
      db.trace(options: [])
      #expect(queries().contains { $0.contains("\"episode\"") })
      for query in queries() {
        let region = try db.makeStatement(sql: query).databaseRegion
        for (table, column) in [
          ("episode", "transcript"), ("episode", "description"), ("podcast", "description"),
        ] {
          #expect(
            !region.isModified(byEventsOfKind: .update(tableName: table, columnNames: [column])),
            "Catalog publication must not read \(table).\(column)"
          )
        }
      }
    }
    let entries = try await file.read().podcasts.flatMap(\.entries)
    #expect(entries.count == 2)
    #expect(entries[0].identity.id == episode.podcast.id.rawValue)
    #expect(entries[0].title == episode.podcastTitle)
    #expect(entries[1].identity.id == episode.id.rawValue)
    #expect(entries[1].identity.feed == episode.feedURL.absoluteString)
    #expect(entries[1].identity.guid == episode.episode.guid.rawValue)
    #expect(entries[1].displayTitle == "Named episode — \(episode.podcastTitle)")
  }

  @Test(
    "a library past the read limit keeps its podcasts, unfinished, and newest finished episodes"
  )
  func boundedPublication() async throws {
    let file = Container.shared.siriCatalogFile()
    let database = Container.shared.appDB().unsafeTestDB
    let publisher = SiriCatalogPublisher(file: file, reader: database)
    try await database.writeWithoutTransaction { publisher.observe($0) }
    // About twice the limit; escaped quotes make encoded titles longer than their raw text.
    let podcastCount = 3
    let episodeCount = 16_800
    let unfinishedCount = 4_200
    let padding = "\"" + String(repeating: ".", count: 4_000) + "\""
    @Sendable func feed(_ podcast: Int) -> String { "https://private-sentinel.invalid/\(podcast)" }
    @Sendable func show(_ podcast: Int) -> String { "Private Sentinel Show \(podcast)" }
    @Sendable func guid(_ episode: Int) -> String { "private-sentinel-guid-\(episode)" }
    @Sendable func title(_ episode: Int) -> String {
      "Private Sentinel Episode \(episode) \(padding)"
    }
    // Synchronous writes let the publication task inherit the log sink.
    let seed: () throws -> Void = {
      try database.writeWithoutTransaction { db in
        try db.inTransaction {
          let podcastIDs = try (0..<podcastCount)
            .map { podcast in
              try Create.unsavedPodcast(
                feedURL: FeedURL(URL.valid(feed(podcast))),
                title: show(podcast)
              )
              .insertAndFetch(db, as: Podcast.self).id
            }
          // Newer episodes get lower IDs, so only publication dates order them.
          for episode in (0..<episodeCount).reversed() {
            try Create.unsavedEpisode(
              podcastId: podcastIDs[episode % podcastCount],
              guid: GUID(guid(episode)),
              title: title(episode),
              pubDate: Date(timeIntervalSince1970: TimeInterval(episode * 60)),
              finishDate: episode < unfinishedCount
                ? nil : Date(timeIntervalSince1970: TimeInterval(episode * 60 + 30))
            )
            .insert(db)
          }
          return .commit
        }
      }
    }
    let logs = try await LogCapture.withSink { sink in
      try seed()
      try await publisher.published()
      return sink.captured().filter { $0.message.hasPrefix("siriCatalogPublication ") }
    }

    let catalog = try await file.read()
    #expect(catalog.podcasts.map(\.title) == (0..<podcastCount).map(show))
    let published = Set(catalog.podcasts.flatMap(\.episodes).map(\.guid))
    let kept = (0..<episodeCount).filter { published.contains(guid($0)) }
    let keptFinished = kept.count - unfinishedCount
    #expect(published.count == kept.count)
    #expect(keptFinished > 0 && kept.count < episodeCount)
    #expect(
      kept == Array(0..<unfinishedCount) + Array((episodeCount - keptFinished)..<episodeCount)
    )
    #if os(iOS)
    for podcast in 0..<podcastCount {
      #expect(
        try catalog.matches(SiriTestIntent.named(show(podcast), type: .podcastShow))
          .map(\.identity.feed) == [feed(podcast)]
      )
    }
    func episodeIntent(_ episode: Int) -> INPlayMediaIntent {
      SiriTestIntent.named(
        title(episode),
        type: .podcastEpisode,
        album: show(episode % podcastCount)
      )
    }
    for episode in [0, episodeCount - 1] {
      #expect(try catalog.matches(episodeIntent(episode)).map(\.identity.guid) == [guid(episode)])
    }
    #expect(throws: SiriMediaFailure.noMatch) {
      try catalog.matches(episodeIntent(unfinishedCount))
    }
    #endif

    #expect(logs.map(\.level) == [.warning])
    let message = try #require(logs.first?.message)
    #expect(
      message.contains(
        "podcasts=\(podcastCount) episodes=\(kept.count) omitted=\(episodeCount - kept.count) "
      )
    )
    #expect(message.contains("oversized=false"))
    for value in ["Private Sentinel", "private-sentinel"] {
      #expect(!message.contains(value), "Diagnostics must not include media metadata")
    }

    // Finishing the oldest unfinished episode makes it the first to omit.
    let finishOldest: () throws -> Void = {
      try database.writeWithoutTransaction { db in
        try db.inTransaction {
          try Episode.filter(Episode.Columns.guid == guid(0))
            .updateAll(db, Episode.Columns.finishDate.set(to: Date()))
          return .commit
        }
      }
    }
    let finishLogs = try await LogCapture.withSink { sink in
      try finishOldest()
      try await publisher.published()
      return sink.captured().filter { $0.message.hasPrefix("siriCatalogPublication ") }
    }
    let reprioritized = try await file.read()
    let republished = Set(reprioritized.podcasts.flatMap(\.episodes).map(\.guid))
    #expect(reprioritized.generation != catalog.generation)
    #expect(!republished.contains(guid(0)))
    #expect(republished.contains(guid(1)) && republished.contains(guid(episodeCount - 1)))
    #expect(finishLogs.count == 1)
  }
}
