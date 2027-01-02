// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKitTesting
import Testing

@Suite("of v63 migration tests", .container)
class V63MigrationTests {
  private let dbQueue: DatabaseQueue
  private let migrator: DatabaseMigrator

  private static let key = "SearchView-displayMode"

  init() async throws {
    self.dbQueue = try DatabaseQueue()
    self.migrator = Schema.makeMigrator()
  }

  private var defaults: FakeKeyValueStore {
    Container.shared.fakeStandardDefaults()
  }

  @Test("removes the orphaned search display-mode key")
  func testRemovesKey() async throws {
    try migrator.migrate(dbQueue, upTo: "v62")
    defaults.set(Data(#""grid""#.utf8), forKey: Self.key)

    try migrator.migrate(dbQueue, upTo: "v63")

    #expect(defaults.data(forKey: Self.key) == nil)
  }

  @Test("leaves the podcasts display-mode key untouched")
  func testLeavesUnrelatedKey() async throws {
    try migrator.migrate(dbQueue, upTo: "v62")
    let value = Data(#""grid""#.utf8)
    defaults.set(value, forKey: "PodcastsList-displayMode")

    try migrator.migrate(dbQueue, upTo: "v63")

    #expect(defaults.data(forKey: "PodcastsList-displayMode") == value)
  }

  @Test("is a no-op when the key is absent")
  func testNoOpWhenAbsent() async throws {
    try migrator.migrate(dbQueue, upTo: "v62")

    try migrator.migrate(dbQueue, upTo: "v63")

    #expect(defaults.data(forKey: Self.key) == nil)
  }
}
