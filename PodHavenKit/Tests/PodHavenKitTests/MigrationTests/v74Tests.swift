// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@Suite("of v74 migration tests", .container)
struct V74MigrationTests {
  private let dbQueue: DatabaseQueue
  private let migrator = Schema.makeMigrator()

  init() throws {
    self.dbQueue = try DatabaseQueue()
  }

  private func defaults() throws -> FakeKeyValueStore {
    try #require(Container.shared.standardDefaults() as? FakeKeyValueStore)
  }

  @Test("v74 removes the legacy key only after the queue import commits")
  func removesLegacyKeyAfterImport() async throws {
    try migrator.migrate(dbQueue, upTo: "v72")
    try await dbQueue.write { db in
      try db.execute(
        sql: """
          INSERT INTO podcast (
            id, feedURL, title, image, description
          ) VALUES (
            900, 'https://example.com/v74.xml', 'Queue Cleanup',
            'https://example.com/v74.jpg', 'Description'
          )
          """
      )
      try db.execute(
        sql: """
          INSERT INTO episode (
            id, podcastId, guid, mediaURL, title, pubDate
          ) VALUES (
            1000, 900, 'v74', 'https://example.com/v74.mp3',
            'Episode', '2026-01-01 00:00:00'
          )
          """
      )
    }
    let defaults = try defaults()
    defaults.set(
      try JSONEncoder().encode([Int64(1_000)]),
      forKey: "transcriptionQueue"
    )

    try migrator.migrate(dbQueue, upTo: "v73")
    #expect(defaults.data(forKey: "transcriptionQueue") != nil)

    try migrator.migrate(dbQueue, upTo: "v74")
    #expect(defaults.data(forKey: "transcriptionQueue") == nil)
    let queuedEpisodeIDs = try await dbQueue.read { db in
      try Int64.fetchAll(
        db,
        sql: """
          SELECT episodeId
          FROM episodeTranscriptionQueue
          ORDER BY position
          """
      )
    }
    #expect(queuedEpisodeIDs == [1_000])
  }

  @Test("v74 cleans up malformed legacy data after v73 safely commits")
  func removesMalformedLegacyKey() throws {
    try migrator.migrate(dbQueue, upTo: "v72")
    let defaults = try defaults()
    defaults.set(Data("not-json".utf8), forKey: "transcriptionQueue")

    try migrator.migrate(dbQueue, upTo: "v73")
    #expect(defaults.data(forKey: "transcriptionQueue") != nil)

    try migrator.migrate(dbQueue, upTo: "v74")
    #expect(defaults.data(forKey: "transcriptionQueue") == nil)
  }
}
