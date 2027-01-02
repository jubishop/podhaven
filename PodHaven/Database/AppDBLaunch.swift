// Copyright Justin Bishop, 2027

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit

extension Container {
  // Opens nothing, so the app calls this before any launch step or intent can read the database.
  func registerAppDB() {
    appDB.register { AppDB.launched }
  }

  @MainActor func initializeAppDB() {
    siriCatalogPublicationDiagnostics()
      .launching(applicationState: uiApplication().applicationState.name)
    _ = appDB()
  }
}

extension AppDB {
  fileprivate static let launched: AppDB = {
    do {
      return try launch(
        path: onDiskURL.path,
        siriCatalogFile: Container.shared.siriCatalogFile()
      )
    } catch {
      Assert.fatal("Failed to initialize onDisk AppDB pool: \(ErrorKit.message(for: error))")
    }
  }()

  static func launch(path: String, siriCatalogFile: SiriCatalogFile) throws -> AppDB {
    try launch(path: path, siriCatalogFile: siriCatalogFile, makeHooks: Hooks.app)
  }
}

extension AppDB.Hooks {
  static func app() -> Self {
    let launchTimeline = Container.shared.launchTimeline()
    let enableWriteProbe = Container.shared.userSettings().$enableWriteProbe
    return Self(
      record: { step in
        switch step {
        case .databaseMigrated:
          launchTimeline.record(.databaseMigrated)
        case .siriCatalogPublicationStarted:
          launchTimeline.record(.siriCatalogPublicationStarted)
        case .siriCatalogPublicationFinished:
          launchTimeline.record(.siriCatalogPublicationFinished)
        }
      },
      startBackgroundTask: { name in
        let backgroundTask = await BackgroundTask.start(withName: name)
        return { await backgroundTask.end() }
      },
      isWriteProbeEnabled: { AppInfo.environment.allowsDiagnostics && enableWriteProbe.value }
    )
  }
}
