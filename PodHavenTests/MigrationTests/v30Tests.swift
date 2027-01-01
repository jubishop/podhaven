// Copyright Justin Bishop, 2026

import Foundation
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of v30 migration tests")
struct V30MigrationTests {

  private func makeTempDir() throws -> URL {
    let url = TestFiles.uniqueURL()
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func jsonObject(at url: URL) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
  }

  @Test("migrates now-playing and queue data from legacy snapshot")
  func migratesNowPlayingAndQueue() throws {
    let dir = try makeTempDir()

    let legacy: [String: Any] = [
      "schemaVersion": 4,
      "nowPlaying": [
        "episodeID": 42,
        "episodeTitle": "Test Episode",
        "podcastTitle": "Test Podcast",
        "pubDateTimestamp": 1_700_000_000.0,
        "durationSeconds": 1800.0,
        "artworkBase64": "AAAA",
      ] as [String: Any],
      "queue": [
        [
          "episodeID": 100,
          "episodeTitle": "Queue Ep 1",
          "pubDateTimestamp": 1_700_000_000.0,
          "durationSeconds": 3600.0,
          "artworkBase64": "BBBB",
        ] as [String: Any]
      ],
      "queueTotalCount": 5,
      "updatedAt": 1_700_000_000.0,
    ]
    let legacyData = try JSONSerialization.data(withJSONObject: legacy)
    try legacyData.write(to: dir.appendingPathComponent("widget-snapshot.json"))

    Schema.migrateWidgetSnapshotFiles(in: dir)

    // Old file should be deleted
    #expect(
      !FileManager.default.fileExists(
        atPath: dir.appendingPathComponent("widget-snapshot.json").path
      )
    )

    // Now-playing file should exist with correct data
    let np = try jsonObject(at: dir.appendingPathComponent("widget-now-playing.json"))
    #expect(Set(np.keys) == ["schemaVersion", "nowPlaying", "updatedAt"])
    #expect(np["schemaVersion"] as? Int == 1)
    #expect(np["updatedAt"] as? Double == 1_700_000_000)
    let nowPlaying = try #require(np["nowPlaying"] as? [String: Any])
    #expect(
      Set(nowPlaying.keys) == [
        "episodeID", "episodeTitle", "podcastTitle", "pubDateTimestamp", "durationSeconds",
      ]
    )
    #expect(nowPlaying["episodeID"] as? Int == 42)
    #expect(nowPlaying["episodeTitle"] as? String == "Test Episode")
    #expect(nowPlaying["podcastTitle"] as? String == "Test Podcast")
    #expect(nowPlaying["pubDateTimestamp"] as? Double == 1_700_000_000)
    #expect(nowPlaying["durationSeconds"] as? Double == 1800)

    // Queue file should exist with correct data
    let q = try jsonObject(at: dir.appendingPathComponent("widget-queue.json"))
    #expect(
      Set(q.keys) == ["schemaVersion", "queue", "queueTotalCount", "artwork", "updatedAt"]
    )
    #expect(q["schemaVersion"] as? Int == 1)
    #expect(q["queueTotalCount"] as? Int == 5)
    #expect(q["updatedAt"] as? Double == 1_700_000_000)
    #expect((q["artwork"] as? [String: Any])?.isEmpty == true)
    let queue = try #require(q["queue"] as? [[String: Any]])
    #expect(queue.count == 1)
    let item = try #require(queue.first)
    #expect(
      Set(item.keys) == ["episodeID", "episodeTitle", "pubDateTimestamp", "durationSeconds"]
    )
    #expect(item["episodeID"] as? Int == 100)
    #expect(item["episodeTitle"] as? String == "Queue Ep 1")
    #expect(item["pubDateTimestamp"] as? Double == 1_700_000_000)
    #expect(item["durationSeconds"] as? Double == 3600)
  }

  @Test("skips gracefully when no legacy file exists")
  func skipsWhenNoLegacyFile() throws {
    let dir = try makeTempDir()

    Schema.migrateWidgetSnapshotFiles(in: dir)

    #expect(
      !FileManager.default.fileExists(
        atPath: dir.appendingPathComponent("widget-now-playing.json").path
      )
    )
    #expect(
      !FileManager.default.fileExists(
        atPath: dir.appendingPathComponent("widget-queue.json").path
      )
    )
  }

  @Test("handles legacy snapshot with nil nowPlaying")
  func handlesMinimalLegacySnapshot() throws {
    let dir = try makeTempDir()

    let legacy: [String: Any] = [
      "schemaVersion": 4,
      "queue": [] as [[String: Any]],
      "queueTotalCount": 0,
      "updatedAt": 1_700_000_000.0,
    ]
    let legacyData = try JSONSerialization.data(withJSONObject: legacy)
    try legacyData.write(to: dir.appendingPathComponent("widget-snapshot.json"))

    Schema.migrateWidgetSnapshotFiles(in: dir)

    let np = try jsonObject(at: dir.appendingPathComponent("widget-now-playing.json"))
    #expect(Set(np.keys) == ["schemaVersion", "updatedAt"])
    #expect(np["schemaVersion"] as? Int == 1)

    // Old file should be deleted
    #expect(
      !FileManager.default.fileExists(
        atPath: dir.appendingPathComponent("widget-snapshot.json").path
      )
    )
  }
}
