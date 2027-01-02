// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKitTesting
import SwiftUI
import Testing

@Suite("of database memory release", .container, .timeLimit(.minutes(5)))
@MainActor struct DatabaseMemoryReleaseTests {
  @DynamicInjected(\.databaseMaintainer) private var databaseMaintainer
  @DynamicInjected(\.fakeBackgroundTasks) private var backgroundTasks

  init() {
    Container.shared.appDB.context(.test) { AppDB.onDisk(at: TestFiles.uniqueURL()) }
      .scope(.cached)
  }

  #if os(iOS)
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
  #endif

  @Test("backgrounding releases the pool's memory before its background task ends")
  func backgroundingReleasesMemory() async throws {
    let filled = try await FilledConnections()

    databaseMaintainer.handleScenePhaseChange(to: .background)
    let task = try await backgroundTasks.awaitFirstTask(named: "databaseMaintenance")
    try await task.awaitEnd()

    try await filled.expectReleased()
  }
}
