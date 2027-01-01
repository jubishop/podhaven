// Copyright Justin Bishop, 2026

import FactoryKit
import GRDB
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@Suite("of v76 migration tests", .container)
struct V76MigrationTests {
  private let dbQueue: DatabaseQueue
  private let migrator = Schema.makeMigrator()

  init() throws {
    self.dbQueue = try DatabaseQueue()
  }

  @Test("v76 adds alwaysTranscribeNewEpisodes defaulting existing podcasts to false")
  func defaultsExistingPodcastsToFalse() async throws {
    #expect(Container.shared.standardDefaults() is FakeKeyValueStore)
    try migrator.migrate(dbQueue, upTo: "v75")
    try await dbQueue.write { db in
      try db.execute(
        sql: """
          INSERT INTO podcast (feedURL, title, image, description)
          VALUES (
            'https://example.com/v76.xml', 'Automatic Transcription',
            'https://example.com/v76.jpg', 'Description'
          )
          """
      )
    }

    try migrator.migrate(dbQueue, upTo: "v76")

    let value = try await dbQueue.read { db in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT alwaysTranscribeNewEpisodes
          FROM podcast
          WHERE feedURL = 'https://example.com/v76.xml'
          """
      )
    }
    #expect(value == false)
  }

  @Test("v76 allows podcasts to opt into automatic transcription")
  func acceptsTrueValue() async throws {
    #expect(Container.shared.standardDefaults() is FakeKeyValueStore)
    try migrator.migrate(dbQueue, upTo: "v76")
    try await dbQueue.write { db in
      try db.execute(
        sql: """
          INSERT INTO podcast (
            feedURL, title, image, description, alwaysTranscribeNewEpisodes
          ) VALUES (
            'https://example.com/v76-opt-in.xml', 'Opted In',
            'https://example.com/v76-opt-in.jpg', 'Description', 1
          )
          """
      )
    }

    let value = try await dbQueue.read { db in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT alwaysTranscribeNewEpisodes
          FROM podcast
          WHERE feedURL = 'https://example.com/v76-opt-in.xml'
          """
      )
    }
    #expect(value == true)
  }
}
