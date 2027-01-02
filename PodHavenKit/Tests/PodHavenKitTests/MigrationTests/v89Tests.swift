// Copyright Justin Bishop, 2026

import Foundation
import GRDB
import PodHavenData
import PodHavenKitTesting
import Testing

@Suite("of v89 migration tests", .container)
struct V89MigrationTests {
  private let dbQueue: DatabaseQueue
  private let migrator = Schema.makeMigrator()

  init() throws {
    self.dbQueue = try DatabaseQueue()
  }

  @Test("v89 starts existing podcasts with no refresh failures or backoff")
  func addsRefreshBackoffColumns() async throws {
    try migrator.migrate(dbQueue, upTo: "v88")
    try await dbQueue.write { db in
      try db.execute(
        sql: """
          INSERT INTO podcast (id, feedURL, title, image, description)
          VALUES (
            890, 'https://example.com/v89.xml', 'Backoff Show',
            'https://example.com/v89.jpg', 'Description'
          )
          """
      )
    }

    try migrator.migrate(dbQueue)

    try await dbQueue.write { db in
      let row = try #require(
        try Row.fetchOne(
          db,
          sql: "SELECT refreshFailureCount, refreshBackoffUntil FROM podcast WHERE id = 890"
        )
      )
      #expect(row["refreshFailureCount"] as Int? == 0)
      #expect(row["refreshBackoffUntil"] as Date? == nil)

      try db.execute(
        sql: """
          INSERT INTO podcast (id, feedURL, title, image, description)
          VALUES (
            891, 'https://example.com/v89-new.xml', 'New Show',
            'https://example.com/v89-new.jpg', 'Description'
          )
          """
      )
      #expect(
        try Int.fetchOne(db, sql: "SELECT refreshFailureCount FROM podcast WHERE id = 891") == 0
      )
      #expect(
        throws: DatabaseError.self,
        performing: {
          try db.execute(sql: "UPDATE podcast SET refreshFailureCount = NULL WHERE id = 891")
        }
      )
    }
  }
}
