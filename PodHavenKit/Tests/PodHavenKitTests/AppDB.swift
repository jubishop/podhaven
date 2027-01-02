// Copyright Justin Bishop, 2027

import GRDB
import PodHavenData
import PodHavenKit

// Outside the app, launching a database records no steps and holds no background task.
extension AppDB.Hooks {
  static let none = Self(
    record: { _ in },
    startBackgroundTask: { _ in {} },
    isWriteProbeEnabled: { false }
  )
}

extension AppDB {
  static func launch(path: String, siriCatalogFile: SiriCatalogFile) throws -> AppDB {
    try launch(path: path, siriCatalogFile: siriCatalogFile, makeHooks: { .none })
  }

  func startSiriCatalog(_ file: SiriCatalogFile) {
    startSiriCatalog(file, hooks: .none)
  }
}

extension SiriCatalogPublisher {
  convenience init(file: SiriCatalogFile, reader: any DatabaseReader) {
    self.init(
      file: file,
      reader: reader,
      startBackgroundTask: AppDB.Hooks.none.startBackgroundTask
    )
  }
}
