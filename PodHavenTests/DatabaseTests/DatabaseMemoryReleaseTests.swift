// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKitTesting
import SQLite3
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("of database memory release", .container, .timeLimit(.minutes(5)))
@MainActor struct DatabaseMemoryReleaseTests {
  private struct Filled {
    let reader: String
    let writerStatementBytes: Int32
  }

  @DynamicInjected(\.appDB) private var appDB
  @DynamicInjected(\.databaseMaintainer) private var databaseMaintainer
  @DynamicInjected(\.fakeApplication) private var fakeApplication

  init() {
    Container.shared.appDB.context(.test) { AppDB.onDisk(at: TestFiles.uniqueURL()) }
      .scope(.cached)
  }

  @Test("the launched pool leaves releasing memory to the app")
  func launchedPoolLeavesMemoryReleaseToApp() async throws {
    let directory = TestFiles.uniqueURL()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    let launched = try AppDB.launch(
      path: directory.appendingPathComponent("db.sqlite").path,
      siriCatalogFile: Container.shared.siriCatalogFile()
    )

    #expect(!launched.unsafeTestDB.configuration.automaticMemoryManagement)
    try await launched.siriCatalogPublished()
  }

  @Test("backgrounding releases the pool's memory before its background task ends")
  func backgroundingReleasesMemory() async throws {
    let filled = try await fillConnections()

    databaseMaintainer.handleScenePhaseChange(to: .background)
    let task = try await fakeApplication.awaitFirstTask(named: "databaseMaintenance")
    try await fakeApplication.awaitEnd(of: task)

    try await expectReleased(since: filled)
  }

  @Test("backgrounding's task ends when it expires while the writer is still busy")
  func backgroundTaskEndsAtExpirationBehindBusyWriter() async throws {
    let filled = try await fillConnections()
    let releaseWriter = try await occupyWriter()
    defer { releaseWriter() }

    databaseMaintainer.handleScenePhaseChange(to: .background)
    let task = try await fakeApplication.awaitFirstTask(named: "databaseMaintenance")
    fakeApplication.expireTask(task)

    #expect(fakeApplication.endCallCount(for: task) == 1)
    #expect(try await readerDescription() == filled.reader)
  }

  @Test("a memory warning releases the pool's memory")
  func memoryWarningReleasesMemory() async throws {
    let filled = try await fillConnections()
    let released = AsyncLatch<Void>()

    let onCapture: @Sendable (LogCapture.Captured) -> Void = { event in
      if event.message == "releaseMemory: released connection memory" { released.open() }
    }
    try await LogCapture.withSink(onCapture: onCapture) { _ in
      Container.shared.memoryWarningMonitor().start()
      Container.shared.notifier()
        .continuation(for: UIApplication.didReceiveMemoryWarningNotification)
        .yield(Notification(name: UIApplication.didReceiveMemoryWarningNotification))
      try await released.wait()
    }

    try await expectReleased(since: filled)
  }

  // MARK: - Helpers

  // Leaves statements cached on the writer and a reader open for a release to free.
  private func fillConnections() async throws -> Filled {
    try await appDB.unsafeTestDB.writeWithoutTransaction { db in
      for value in 0..<50 { _ = try db.cachedStatement(sql: "SELECT \(value)") }
    }
    return Filled(
      reader: try await readerDescription(),
      writerStatementBytes: try await writerStatementBytes()
    )
  }

  private func expectReleased(since filled: Filled) async throws {
    let reader = try await readerDescription()
    let writerStatementBytes = try await writerStatementBytes()
    #expect(reader != filled.reader)
    #expect(writerStatementBytes < filled.writerStatementBytes / 2)
  }

  // A reader the pool opens anew has a new description.
  private func readerDescription() async throws -> String {
    try await appDB.reader.read { db in db.description }
  }

  private func writerStatementBytes() async throws -> Int32 {
    let (status, bytes) = try await appDB.unsafeTestDB.writeWithoutTransaction { db in
      var current: Int32 = 0
      var highwater: Int32 = 0
      let status = unsafe sqlite3_db_status(
        db.sqliteConnection,
        SQLITE_DBSTATUS_STMT_USED,
        &current,
        &highwater,
        0
      )
      return (status, current)
    }
    #expect(status == SQLITE_OK)
    return bytes
  }

  // Holds the writer, as a long write would, until the returned closure runs.
  private func occupyWriter() async throws -> @Sendable () -> Void {
    let started = AsyncLatch<(any Error)?>()
    let released = AsyncLatch<Void>()
    appDB.unsafeTestDB.asyncWriteWithoutTransaction { db in
      db.add(
        function: DatabaseFunction("writerHeld", argumentCount: 0, pure: false) { _ in
          started.open(nil)
          return !released.isOpen
        }
      )
      do {
        try db.execute(
          sql: """
            WITH RECURSIVE held(x) AS (VALUES(1) UNION ALL SELECT x FROM held WHERE writerHeld())
            SELECT count(*) FROM held
            """
        )
      } catch {
        started.open(error)
      }
    }
    do {
      if let error = try await started.wait() { throw error }
    } catch {
      released.open()
      throw error
    }
    return { released.open() }
  }
}
