// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of AppDB export", .container)
struct AppDBExportTests {
  @DynamicInjected(\.appDB) private var appDB
  @DynamicInjected(\.repo) private var repo

  @Test("exportSnapshot writes a standalone readable database")
  func exportSnapshotIsStandalone() async throws {
    try await insertPodcast()

    let exportURL = TestFiles.uniqueURL().appendingPathExtension("sqlite")

    try await appDB.exportSnapshot(to: exportURL)
    #expect(!FileManager.default.fileExists(atPath: exportURL.path + "-wal"))
    #expect(!FileManager.default.fileExists(atPath: exportURL.path + "-shm"))

    #expect(try await podcastCount(at: exportURL) == 1)
  }

  @Test("exportSnapshot(named:in:) keeps only the latest snapshot")
  func exportSnapshotInDirectoryKeepsLatest() async throws {
    let directory = TestFiles.uniqueURL()
    try await insertPodcast()
    let first = try await appDB.exportSnapshot(named: "db.sqlite", in: directory)

    try await insertPodcast()
    let second = try await appDB.exportSnapshot(named: "db.sqlite", in: directory)

    #expect(second == first)
    #expect(try FileManager.default.subpathsOfDirectory(atPath: directory.path) == ["db.sqlite"])
    #expect(try await podcastCount(at: second) == 2)
  }

  @Test("exportSnapshot(named:in:) leaves a reader its earlier snapshot")
  func exportSnapshotInDirectoryPreservesOpenReader() async throws {
    let directory = TestFiles.uniqueURL()
    try await insertPodcast()
    let first = try await appDB.exportSnapshot(named: "db.sqlite", in: directory)
    let earlierData = try Data(contentsOf: first)
    let reader = try FileHandle(forReadingFrom: first)

    try await insertPodcast()
    _ = try await appDB.exportSnapshot(named: "db.sqlite", in: directory)

    #expect(try reader.readToEnd() == earlierData)
    try reader.close()
  }

  @Test("exportSnapshot(named:in:) removes leftovers of an interrupted export")
  func exportSnapshotInDirectoryRemovesLeftovers() async throws {
    let directory = TestFiles.uniqueURL()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("partial".utf8).write(to: directory.appendingPathComponent(UUID().uuidString))
    try await insertPodcast()

    let exportURL = try await appDB.exportSnapshot(named: "db.sqlite", in: directory)

    #expect(try FileManager.default.subpathsOfDirectory(atPath: directory.path) == ["db.sqlite"])
    #expect(try await podcastCount(at: exportURL) == 1)
  }

  @Test("exportSnapshot(named:in:) leaves no copy behind when it fails")
  func exportSnapshotInDirectoryFailureRemovesCopy() async throws {
    let directory = TestFiles.uniqueURL()
    try await insertPodcast()

    await #expect(throws: (any Error).self) {
      try await appDB.exportSnapshot(named: "missing/db.sqlite", in: directory)
    }

    #expect(!FileManager.default.fileExists(atPath: directory.path))
  }

  @Test("removeSnapshots leaves no snapshot behind")
  func removeSnapshots() async throws {
    let directory = TestFiles.uniqueURL()
    try await insertPodcast()
    _ = try await appDB.exportSnapshot(named: "db.sqlite", in: directory)

    await appDB.removeSnapshots(in: directory)

    #expect(!FileManager.default.fileExists(atPath: directory.path))
  }

  // MARK: - Helpers

  private func insertPodcast() async throws {
    try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )
  }

  private func podcastCount(at url: URL) async throws -> Int {
    let exportDB = try DatabaseQueue(path: url.path)
    return try await exportDB.read { db in
      try Podcast.fetchCount(db)
    }
  }
}
