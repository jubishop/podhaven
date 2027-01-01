// Copyright Justin Bishop, 2026

import GRDB
import PodHavenKit
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of v92 migration tests", .container)
struct V92MigrationTests {
  private let appDB = AppDB.inMemory(migrate: false)
  private let migrator = Schema.makeMigrator()

  @Test("v92 never checks the whole library's foreign keys")
  func neverChecksLibraryForeignKeys() async throws {
    try migrator.migrate(appDB.unsafeTestDB, upTo: "v91")
    let statements = ThreadSafe<[String]>([])
    try await appDB.unsafeTestDB.write { db in
      db.trace { event in
        guard case .statement(let statement) = event else { return }
        let sql = statement.sql
        statements { $0.append(sql) }
      }
    }

    try migrator.migrate(appDB.unsafeTestDB, upTo: "v92")

    try await appDB.unsafeTestDB.write { db in db.trace(options: []) }
    #expect(statements().contains { $0.contains("newEpisodeAutomationJob") })
    #expect(!statements().contains { $0.contains("foreign_key_check") })
  }

  @Test("v92 creates empty new-episode automation jobs that go with their episode")
  func createsEmptyCascadingJobs() async throws {
    try migrator.migrate(appDB.unsafeTestDB, upTo: "v91")
    try await appDB.unsafeTestDB.write { db in
      try db.execute(
        sql: """
          INSERT INTO podcast (
            id, feedURL, title, image, description, subscriptionDate, cacheAllEpisodes
          ) VALUES (
            920, 'https://example.com/v92.xml', 'Automation Show',
            'https://example.com/v92.jpg', 'Description', '2026-01-01 00:00:00', 'cache'
          )
          """
      )
      try db.execute(
        sql: """
          INSERT INTO episode (id, podcastId, guid, mediaURL, title, pubDate)
          VALUES (
            921, 920, 'v92-1', 'https://example.com/v92-1.mp3', 'Historical Episode',
            '2026-01-01 00:00:00'
          )
          """
      )
    }

    try migrator.migrate(appDB.unsafeTestDB, upTo: "v92")

    try await appDB.unsafeTestDB.write { db in
      let jobCount = "SELECT COUNT(*) FROM newEpisodeAutomationJob"
      #expect(try Int.fetchOne(db, sql: jobCount) == 0)

      let insertJob = "INSERT INTO newEpisodeAutomationJob (episodeId, kind) VALUES (921, ?)"
      for kind in ["transcription", "cache", "notification"] {
        try db.execute(sql: insertJob, arguments: [kind])
      }
      for invalidKind in ["cache", "unknown", nil] {
        #expect(throws: DatabaseError.self) {
          try db.execute(sql: insertJob, arguments: [invalidKind])
        }
      }
      #expect(try Int.fetchOne(db, sql: jobCount) == 3)

      try db.execute(sql: "DELETE FROM episode WHERE id = 921")
      #expect(try Int.fetchOne(db, sql: jobCount) == 0)
    }
  }
}
