// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import Logging
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Tagged
import Testing
import UIKit

@testable import PodHaven

@Suite("of Siri catalog publication diagnostics", .container)
struct SiriCatalogPublicationDiagnosticsTests {
  private func publicationLogs(_ sink: LogCapture.Sink) -> [LogCapture.Captured] {
    sink.captured().filter { $0.message.hasPrefix("siriCatalogPublication ") }
  }

  @Test(
    "launch summaries report open and check time, launch state, size limit, omission, and slow thresholds"
  )
  func launchSummaries() throws {
    let diagnostics = Container.shared.siriCatalogPublicationDiagnostics()
    diagnostics.launching(applicationState: .background)
    try LogCapture.withSink { sink in
      for (open, check, fetch, omitted, bytes) in [
        (
          Duration.milliseconds(120), Duration.milliseconds(7), Duration.milliseconds(300), 0,
          SiriCatalogFile.maximumBytes + 1
        ),
        (.milliseconds(1_500), .milliseconds(1), .milliseconds(1), 0, 10),
        (.milliseconds(1), .milliseconds(1), .milliseconds(1_000), 0, 10),
        (.milliseconds(1), .milliseconds(1), .milliseconds(1), 4, SiriCatalogFile.maximumBytes),
        (.milliseconds(1), .milliseconds(1_000), .milliseconds(1), 0, 10),
        (
          .milliseconds(999), .milliseconds(999), .milliseconds(799), 0,
          SiriCatalogFile.maximumBytes
        ),
      ] {
        diagnostics.record(
          .init(
            trigger: .launch(openDuration: open, checkDuration: check),
            fetchDuration: fetch,
            writeDuration: .milliseconds(200),
            podcasts: 2,
            episodes: 3,
            omittedEpisodes: omitted,
            bytes: bytes
          )
        )
      }
      let logs = publicationLogs(sink)
      #expect(logs.map(\.level) == [.warning, .warning, .warning, .warning, .warning, .debug])
      #expect(
        logs.first?.message
          == "siriCatalogPublication trigger=launch skipped=false checkMs=7 publishMs=500 "
          + "fetchMs=300 writeMs=200 podcasts=2 episodes=3 omitted=0 bytes=33554433 "
          + "maxBytes=33554432 oversized=true openMs=120 appState=background suppressed=0"
      )
      try #require(logs.count == 6)
      #expect(
        logs[3].message
          .contains(
            "episodes=3 omitted=4 bytes=33554432 maxBytes=33554432 oversized=false openMs=1 "
          )
      )
      #expect(logs[4].message.contains("skipped=false checkMs=1000 "))
      #expect(logs.last?.message.contains("oversized=false openMs=999") == true)
    }
  }

  @Test("skipped launch summaries report the kept catalog and warn only when slow")
  func skippedLaunchSummaries() {
    let diagnostics = Container.shared.siriCatalogPublicationDiagnostics()
    diagnostics.launching(applicationState: .background)
    LogCapture.withSink { sink in
      for (open, check) in [
        (Duration.milliseconds(37), Duration.milliseconds(12)),
        (.milliseconds(1_000), .milliseconds(1)),
        (.milliseconds(1), .milliseconds(1_000)),
      ] {
        diagnostics.recordSkip(openDuration: open, checkDuration: check, bytes: 512)
      }
      let logs = publicationLogs(sink)
      #expect(logs.map(\.level) == [.debug, .warning, .warning])
      #expect(
        logs.first?.message
          == "siriCatalogPublication trigger=launch skipped=true checkMs=12 publishMs=none "
          + "fetchMs=none writeMs=none podcasts=none episodes=none omitted=none bytes=512 "
          + "maxBytes=33554432 oversized=false openMs=37 appState=background suppressed=0"
      )
    }
  }

  @Test("a launch republication that a commit supersedes reports one launch summary")
  func supersededLaunchPublication() async throws {
    Container.shared.siriCatalogPublicationDiagnostics().launching(applicationState: .background)
    let database = Container.shared.appDB().unsafeTestDB
    let committed = ThreadSafe(false)
    // The first staged catalog lands after a library commit that makes it stale.
    let file = SiriCatalogFile(
      url: Container.shared.siriCatalogFile().url,
      replaceContents: { data, url in
        if !data.isEmpty, !committed() {
          committed(true)
          try database.write { db in try Create.unsavedPodcast(title: "Show").insert(db) }
        }
        try data.write(to: url, options: .atomic)
      }
    )
    let publisher = SiriCatalogPublisher(file: file, reader: database)
    let finished = ThreadSafe(0)
    // Synchronous writes let the publication task inherit the log sink.
    let launch: () -> Void = {
      database.writeWithoutTransaction { db in
        publisher.observe(db)
        publisher.launch(db, openDuration: .milliseconds(37)) { finished { $0 += 1 } }
      }
    }
    let rename: () throws -> Void = {
      try database.write { db in
        _ = try Podcast.all().updateAll(db, Podcast.Columns.title.set(to: "Renamed show"))
      }
    }
    let launchLogs = try await LogCapture.withSink { sink in
      launch()
      try await publisher.published()
      return publicationLogs(sink)
    }

    #expect(committed())
    #expect(finished() == 1)
    #expect(try await file.read().podcasts.map(\.title) == ["Show"])
    #expect(launchLogs.count == 1)
    let message = try #require(launchLogs.first?.message)
    #expect(message.hasPrefix("siriCatalogPublication trigger=launch skipped=false checkMs="))
    #expect(message.contains(" podcasts=1 episodes=0 omitted=0 "))
    #expect(message.hasSuffix(" openMs=37 appState=background suppressed=0"))

    let commitLogs = try await LogCapture.withSink { sink in
      try rename()
      try await publisher.published()
      return publicationLogs(sink)
    }
    #expect(finished() == 1)
    #expect(commitLogs.count == 1)
    #expect(commitLogs.first?.message.hasPrefix("siriCatalogPublication trigger=commit ") == true)
  }

  @Test("slow commit publications warn privately at most once per interval")
  func slowCommits() async throws {
    let clock = Container.shared.fakeContinuousClock()
    clock.freeze()
    let url = Container.shared.siriCatalogFile().url
    let file = SiriCatalogFile(
      url: url,
      replaceContents: { data, url in
        if !data.isEmpty { clock.advance(by: .seconds(2)) }
        try data.write(to: url, options: .atomic)
      }
    )
    let database = Container.shared.appDB().unsafeTestDB
    let publisher = SiriCatalogPublisher(file: file, reader: database)
    try await database.writeWithoutTransaction { publisher.observe($0) }
    // A synchronous write lets the publication task inherit the log sink and fake clock.
    func insert(_ index: Int) throws {
      try database.writeWithoutTransaction { db in
        try db.inTransaction {
          let podcast =
            try Create.unsavedPodcast(
              feedURL: FeedURL(URL.valid("https://private-sentinel.invalid/\(index)")),
              title: "Private Sentinel Title \(index)"
            )
            .insertAndFetch(db, as: Podcast.self)
          _ =
            try Create.unsavedEpisode(
              podcastId: podcast.id,
              guid: GUID("private-sentinel-guid-\(index)"),
              title: "Private Sentinel Episode \(index)"
            )
            .insertAndFetch(db, as: Episode.self)
          return .commit
        }
      }
    }
    func commit(_ index: Int) async throws -> [LogCapture.Captured] {
      try await LogCapture.withSink { sink in
        try insert(index)
        try await publisher.published()
        return publicationLogs(sink)
      }
    }

    let first = try await commit(1)
    #expect(first.map(\.level) == [.warning])
    let message = try #require(first.first?.message)
    #expect(
      message.hasPrefix(
        "siriCatalogPublication trigger=commit skipped=false checkMs=none publishMs=2000 "
          + "fetchMs=0 writeMs=2000 podcasts=1 episodes=1 omitted=0 bytes="
      )
    )
    #expect(message.hasSuffix("oversized=false openMs=none appState=none suppressed=0"))
    #expect(message.utf8.count <= 512)
    for value in ["Private Sentinel", "private-sentinel"] {
      #expect(!message.contains(value), "Diagnostics must not include media metadata")
    }

    #expect(try await commit(2).map(\.level) == [.debug])
    clock.advance(by: .seconds(15 * 60))
    let third = try await commit(3)
    #expect(third.map(\.level) == [.warning])
    #expect(third.first?.message.contains("podcasts=3 episodes=3") == true)
    #expect(third.first?.message.hasSuffix("suppressed=1") == true)
  }
}
