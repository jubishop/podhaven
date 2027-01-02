// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@Suite("of AppDB launch migrations", .container, .timeLimit(.minutes(5)))
struct AppDBLaunchMigrationTests {
  // A library last opened by a build whose schema stops at `version`.
  private func library(migratedThrough version: String) throws -> URL {
    let directory = TestFiles.uniqueURL()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let path = directory.appendingPathComponent("db.sqlite")
    let queue = try DatabaseQueue(path: path.path)
    try Schema.makeMigrator().migrate(queue, upTo: version)
    try queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO podcast (id, feedURL, title, image, description)
          VALUES (
            1, 'https://example.com/feed.xml', 'Committed show',
            'https://example.com/image.jpg', 'Description'
          );
          INSERT INTO episode (id, podcastId, guid, mediaURL, title, pubDate, description)
          VALUES (
            1, 1, 'guid', 'https://example.com/1.mp3', 'Committed episode',
            '2026-01-01 00:00:00', 'Description'
          )
          """
      )
    }
    try queue.close()
    return path
  }

  @Test("reads, writes, and observations issued at launch see the fully migrated schema")
  func operationsWaitForPendingMigrations() async throws {
    let path = try library(migratedThrough: "v85")

    let appDB = try AppDB.launch(
      path: path.path,
      siriCatalogFile: Container.shared.siriCatalogFile()
    )
    // v89 adds refreshFailureCount, so each of these fails against the schema launch found.
    async let wrote: Void = appDB.writer.write { db in
      try db.execute(sql: "UPDATE podcast SET refreshFailureCount = 3")
    }
    async let counted = appDB.reader.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM podcast WHERE refreshFailureCount >= 0")
    }
    let observation = appDB.reader.observe { db in
      try Int.fetchOne(db, sql: "SELECT refreshFailureCount FROM podcast")
    }

    try await wrote
    #expect(try await counted == 1)
    for try await failures in observation where failures == 3 { break }
    #expect(
      try await appDB.reader.read { db in try Schema.makeMigrator().hasCompletedMigrations(db) }
    )
    try await appDB.siriCatalogPublished()
  }

  @Test("a library without the settings migrations finishes them before launch returns")
  func settingsMigrationsFinishBeforeLaunchReturns() async throws {
    let path = try library(migratedThrough: "v70")
    let defaults = Container.shared.standardDefaults()
    defaults.set("Dark", forKey: "appearanceMode")
    defaults.set(Data("[]".utf8), forKey: "transcriptionQueue")

    let appDB = try AppDB.launch(
      path: path.path,
      siriCatalogFile: Container.shared.siriCatalogFile()
    )

    // v74 removes the key; launch reads settings right after it returns.
    #expect(defaults.data(forKey: "transcriptionQueue") == nil)
    // v71 rewrites this one, which settings read any earlier would miss.
    #expect(Container.shared.userSettings().appearanceMode == .dark)
    try await appDB.siriCatalogPublished()
  }

  @Test("the launch Siri catalog check runs once pending migrations finish")
  func siriCatalogLaunchCheckFollowsPendingMigrations() async throws {
    let path = try library(migratedThrough: "v84")
    let url = path.deletingLastPathComponent().appendingPathComponent("siri-media.json")
    try SiriCatalogFile(url: url)
      .write(
        SiriCatalog(podcasts: [
          .init(id: 1, feed: "https://stale.test", title: "Stale show", episodes: [])
        ])
      )
    let storage = FakeSiriCatalogStorage()
    defer { storage.release() }
    let file = storage.catalogFile(at: url)

    let appDB = try AppDB.launch(path: path.path, siriCatalogFile: file)
    let renamed = Task {
      try await appDB.writer.write { db in
        try db.execute(sql: "UPDATE podcast SET title = 'Renamed show'")
      }
    }
    try await storage.catalogWriteHeld.wait()
    try await renamed.valueUnlessCancelled()
    await #expect(throws: (any Error).self, "Readers saw an unverified catalog") {
      try await file.read()
    }

    storage.release()
    try await appDB.siriCatalogPublished()
    #expect(
      try await file.read().podcasts.flatMap(\.entries).map(\.displayTitle) == [
        "Renamed show", "Committed episode — Renamed show",
      ]
    )
  }

  @Test("launch marks its pending migrations and then its Siri catalog publication")
  func launchIsMarked() async throws {
    let path = try library(migratedThrough: "v85")
    let start = Date.now
    Container.shared.launchProcess.register {
      LaunchProcess(pid: 501, start: start, prewarmed: false)
    }

    let appDB = try AppDB.launch(
      path: path.path,
      siriCatalogFile: Container.shared.siriCatalogFile()
    )
    try await appDB.siriCatalogPublished()

    Container.shared.launchProcess.register {
      LaunchProcess(pid: 502, start: start.addingTimeInterval(86_400), prewarmed: false)
    }
    Container.shared.launchTimeline.reset(.scope)
    let context = Container.shared.launchTimeline().crashContext(pid: 501, endingBy: .now)
    let milestones = try #require(context["millisecondsAfterOrigin"] as? [String: Int])
    let steps = [
      "databaseMigrated", "siriCatalogPublicationStarted", "siriCatalogPublicationFinished",
    ]
    #expect(Set(milestones.keys) == Set(steps))
    let times = steps.compactMap { milestones[$0] }
    #expect(times == times.sorted())
  }
}
