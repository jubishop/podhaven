// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import Logging
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@Suite("of WriteProbe tests", .container, .timeLimit(.minutes(5)))
struct WriteProbeTests {
  private func createTable(in database: some DatabaseWriter) throws {
    try database.write { db in
      try db.create(table: "probeTest") { $0.autoIncrementedPrimaryKey("id") }
    }
  }

  private func probeDatabase() throws -> (DatabaseQueue, WriteProbe) {
    let database = try DatabaseQueue()
    try createTable(in: database)
    let probe = WriteProbe(enabled: Container.shared.userSettings().$enableWriteProbe)
    database.add(transactionObserver: probe, extent: .databaseLifetime)
    return (database, probe)
  }

  private func write(
    _ database: some DatabaseWriter,
    beforeCommit: () -> Void = {}
  ) throws -> [LogCapture.Captured] {
    try database.writeWithoutTransaction { db in
      try LogCapture.withSink { sink in
        try db.inTransaction {
          try db.execute(sql: "INSERT INTO probeTest DEFAULT VALUES")
          beforeCommit()
          return .commit
        }
        return sink.captured().filter { $0.label == "Database/WriteProbe" }
      }
    }
  }

  @Test("a launched database logs its commits while the saved setting is on")
  func launchedDatabase() async throws {
    AppInfo.environment = .testFlight
    Container.shared.userSettings().$enableWriteProbe.new(true)
    let appDB = try AppDB.launch(
      path: TestFiles.uniqueURL().path,
      siriCatalogFile: Container.shared.siriCatalogFile()
    )
    try await appDB.siriCatalogPublished()
    try createTable(in: appDB.unsafeTestDB)
    let logs = try write(appDB.unsafeTestDB)
    #expect(logs.contains { $0.message.contains("tables: probeTest, 1 row events") })
  }

  @Test("saved TestFlight probe preference cannot enable App Store diagnostics")
  func savedPreferenceInAppStore() throws {
    AppInfo.environment = .testFlight
    Container.shared.userSettings().$enableWriteProbe.new(true)
    Container.shared.userSettings.reset()
    #expect(Container.shared.userSettings().enableWriteProbe)

    AppInfo.environment = .appStore
    let (database, probe) = try probeDatabase()
    #expect(!probe.observes(eventsOfKind: .insert(tableName: "probeTest")))
    #expect(try write(database).isEmpty)
  }

  @Test("losing eligibility before commit discards collected diagnostics")
  func distributionChangesDuringTransaction() throws {
    AppInfo.environment = .testFlight
    Container.shared.userSettings().$enableWriteProbe.new(true)
    let (database, _) = try probeDatabase()

    #expect(try write(database) { AppInfo.environment = .appStore }.isEmpty)

    AppInfo.environment = .testFlight
    let nextWrite = try write(database)
    #expect(nextWrite.contains { $0.message.contains("tables: probeTest, 1 row events") })
    #expect(nextWrite.contains { $0.message.contains("DB commit backtrace") })
  }

  @Test(
    "eligible environments retain live probe toggling",
    arguments: [EnvironmentType.iPhoneDev, .macDev, .simulator, .testFlight]
  )
  func liveProbeToggle(_ environment: EnvironmentType) throws {
    AppInfo.environment = environment
    let (database, probe) = try probeDatabase()
    let enableWriteProbe = Container.shared.userSettings().$enableWriteProbe
    #expect(!probe.observes(eventsOfKind: .insert(tableName: "probeTest")))
    #expect(try write(database).isEmpty)

    enableWriteProbe.new(true)
    #expect(probe.observes(eventsOfKind: .insert(tableName: "probeTest")))
    let logs = try write(database)
    #expect(logs.contains { $0.message.contains("tables: probeTest, 1 row events") })
    #expect(logs.contains { $0.message.contains("DB commit backtrace (sampled)") })

    enableWriteProbe.new(false)
    #expect(!probe.observes(eventsOfKind: .insert(tableName: "probeTest")))
    #expect(try write(database).isEmpty)
  }

  @Test("a saved probe preference waits until TestFlight is confirmed")
  func delayedDetection() async throws {
    AppInfo.environment = .deployed
    Container.shared.userSettings().$enableWriteProbe.new(true)
    let (database, probe) = try probeDatabase()
    #expect(!probe.observes(eventsOfKind: .insert(tableName: "probeTest")))

    Container.shared.appDistributor.register { { .testFlight } }
    await AppInfo.finalizeEnvironment()

    #expect(probe.observes(eventsOfKind: .insert(tableName: "probeTest")))
    #expect(try write(database).contains { $0.message.contains("DB commit backtrace") })
  }

  @Test("disabled probes do not collect event timing")
  func disabledProbeDoesNotCollectTiming() throws {
    AppInfo.environment = .appStore
    Container.shared.userSettings().$enableWriteProbe.new(true)
    let calls = ThreadSafe(0)
    let now = ContinuousClock().now
    Container.shared.continuousClockNow.context(.test) {
      {
        calls { $0 += 1 }
        return now
      }
    }
    Container.shared.continuousClockNow.reset(.scope)
    let (database, _) = try probeDatabase()
    #expect(try write(database).isEmpty)
    #expect(calls() == 0)
  }
}
