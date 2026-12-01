// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Logging
import SwiftUI
import UniformTypeIdentifiers

extension Container {
  var databaseExportDirectory: Factory<URL> {
    Factory(self) {
      FileManager.default.temporaryDirectory
        .appendingPathComponent("DatabaseExport", isDirectory: true)
    }
  }
}

@Observable @MainActor final class DatabaseExportViewModel {
  @ObservationIgnored @DynamicInjected(\.alert) private var alert
  @ObservationIgnored @DynamicInjected(\.appDB) private var appDB
  @ObservationIgnored @DynamicInjected(\.databaseExportDirectory) private var exportDirectory
  @ObservationIgnored @DynamicInjected(\.simulatorHostDesktop) private var simulatorHostDesktop

  private static let log = Log.as(LogSubsystem.Database.appDB)

  private(set) var exportDocument: DatabaseDocument?
  var isExporting = false

  func startExport() {
    do {
      exportDocument = DatabaseDocument(data: try appDB.exportSnapshotData(in: exportDirectory))
    } catch {
      Self.log.caughtError("Database export: failed to prepare snapshot", error)
      alert(title: "Failed to Export Database", "Could not prepare the database snapshot.")
      return
    }
    isExporting = true
  }

  func copyToHostDesktop() {
    guard let hostDesktop = simulatorHostDesktop else {
      Self.log.error("Database export: SIMULATOR_HOST_HOME unset; cannot copy snapshot")
      alert(title: "Failed to Export Database", "Simulator host path unavailable.")
      return
    }
    let destination = hostDesktop.appending(path: DatabaseDocument.exportFilename)
    do {
      try appDB.exportSnapshot(to: destination)
    } catch {
      Self.log.caughtError("Database export: failed to copy snapshot to host Desktop", error)
      alert(title: "Failed to Export Database", "Could not copy the database to the Mac.")
      return
    }
    alert(title: "Database Saved", "Saved to \(destination.path)")
  }

  func completeExport(_ result: Result<URL, any Error>) {
    exportDocument = nil
    switch result {
    case .success, .failure(CocoaError.userCancelled):
      return
    case .failure(let error):
      Self.log.caughtError("Database export: failed to write snapshot", error)
      alert(title: "Failed to Export Database", "Could not export the database.")
    }
  }
}

struct DatabaseDocument: FileDocument {
  static let exportFilename = "db.sqlite"
  static let contentType = UTType(filenameExtension: "sqlite") ?? .data
  static var readableContentTypes: [UTType] { [contentType] }
  static var writableContentTypes: [UTType] { [contentType] }

  let data: Data

  init(data: Data) {
    self.data = data
  }

  init(configuration: ReadConfiguration) throws {
    self.data = configuration.file.regularFileContents ?? Data()
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}
