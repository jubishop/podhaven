// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKitTesting
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("of the app's part in releasing database memory", .container, .timeLimit(.minutes(5)))
@MainActor struct DatabaseMemoryReleaseTests {
  @DynamicInjected(\.appDB) private var appDB
  @DynamicInjected(\.databaseMaintainer) private var databaseMaintainer
  @DynamicInjected(\.fakeApplication) private var fakeApplication

  init() {
    Container.shared.appDB.context(.test) { AppDB.onDisk(at: TestFiles.uniqueURL()) }
      .scope(.cached)
  }

  @Test("backgrounding's task ends when it expires while the writer is still busy")
  func backgroundTaskEndsAtExpirationBehindBusyWriter() async throws {
    let filled = try await FilledConnections()
    let releaseWriter = try await occupyWriter()
    defer { releaseWriter() }

    databaseMaintainer.handleScenePhaseChange(to: .background)
    let task = try await fakeApplication.awaitFirstTask(named: "databaseMaintenance")
    fakeApplication.expireTask(task)

    #expect(fakeApplication.endCallCount(for: task) == 1)
    #expect(try await filled.isReaderOpen())
  }

  @Test("a memory warning releases the pool's memory")
  func memoryWarningReleasesMemory() async throws {
    let filled = try await FilledConnections()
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

    try await filled.expectReleased()
  }

  // MARK: - Helpers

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
