// Copyright Justin Bishop, 2026

import Foundation
import GRDB
import PodHavenData
import PodHavenKitTesting
import Testing

@Suite("of v67 migration tests", .container)
class V67MigrationTests {
  private let dbQueue: DatabaseQueue
  private let migrator: DatabaseMigrator

  init() async throws {
    self.dbQueue = try DatabaseQueue()
    self.migrator = Schema.makeMigrator()
  }

  // MARK: - Fixture

  private func seedEpisodeAtV66() async throws {
    try migrator.migrate(dbQueue, upTo: "v66")

    try await dbQueue.write { db in
      try db.execute(
        sql: """
          INSERT INTO podcast (
            id, feedURL, title, image, description, link, lastUpdate,
            subscriptionDate, creationDate, defaultPlaybackRate,
            queueAllEpisodes, cacheAllEpisodes, notifyNewEpisodes, iTunesID,
            contentUpdatedAt
          ) VALUES (
            700, 'https://example.com/v66.xml', 'V66 Podcast',
            'https://example.com/img.jpg', 'Description',
            NULL, '2024-01-01 00:00:00', NULL, '2024-01-01 00:00:00',
            1.0, 'never', 'never', 0, NULL, '2024-01-01 00:00:00'
          )
          """
      )
      try db.execute(
        sql: """
          INSERT INTO episode (
            id, podcastId, guid, mediaURL, title, pubDate, creationDate,
            contentUpdatedAt, currentTime, maxPlaybackTime, saveInCache,
            downloading
          ) VALUES (
            710, 700, 'guid-1', 'https://example.com/ep1.mp3',
            'Episode One', '2024-02-01 00:00:00', '2024-02-01 00:00:00',
            '2024-02-01 00:00:00', 0, 0, 0, 0
          )
          """
      )
    }
  }

  @Test("v67 adds a nullable transcript column, NULL for existing episodes")
  func addsNullableTranscriptColumn() async throws {
    try await seedEpisodeAtV66()

    try migrator.migrate(dbQueue, upTo: "v67")

    let transcript = try await dbQueue.read { db in
      try String.fetchOne(db, sql: "SELECT transcript FROM episode WHERE id = 710")
    }
    #expect(transcript == nil)
  }

  @Test("v67 stores timed-segment transcript JSON")
  func storesTranscriptJSON() async throws {
    try await seedEpisodeAtV66()
    try migrator.migrate(dbQueue, upTo: "v67")

    let json =
      #"{"segments":[{"start":0,"text":"Hello"}],"locale":"en-US","createdAt":760000000,"modelRevision":1}"#
    try await dbQueue.write { db in
      try db.execute(
        sql: """
          INSERT INTO episode (
            id, podcastId, guid, mediaURL, title, pubDate, creationDate,
            contentUpdatedAt, currentTime, maxPlaybackTime, saveInCache,
            downloading, transcript
          ) VALUES (
            711, 700, 'guid-2', 'https://example.com/ep2.mp3',
            'Episode Two', '2024-02-02 00:00:00', '2024-02-02 00:00:00',
            '2024-02-02 00:00:00', 0, 0, 0, 0, ?
          )
          """,
        arguments: [json]
      )
    }

    let stored = try await dbQueue.read { db in
      try String.fetchOne(db, sql: "SELECT transcript FROM episode WHERE id = 711")
    }
    #expect(stored == json)
  }
}
