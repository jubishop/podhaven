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

  // One for the whole app, so that no two exports overlap in the directory above.
  @MainActor var databaseExportViewModel: Factory<DatabaseExportViewModel> {
    Factory(self) { DatabaseExportViewModel() }.scope(.cached)
  }
}

@Observable @MainActor final class DatabaseExportViewModel {
  @ObservationIgnored @DynamicInjected(\.alert) private var alert
  @ObservationIgnored @DynamicInjected(\.appDB) private var appDB
  @ObservationIgnored @DynamicInjected(\.databaseExportDirectory) private var exportDirectory
  @ObservationIgnored @DynamicInjected(\.simulatorHostDesktop) private var simulatorHostDesktop

  private static let log = Log.as(LogSubsystem.Database.appDB)

  enum State {
    case idle
    case preparing
  }

  struct SharedSnapshot: Identifiable {
    let id = UUID()
    let url: URL
  }

  private(set) var state = State.idle
  private(set) var exportDocument: DatabaseDocument?
  var isExporting = false
  var sharedSnapshot: SharedSnapshot?

  fileprivate init() {}

  func startSharing() async {
    await prepare(failureMessage: "Could not prepare the database snapshot.") {
      sharedSnapshot = SharedSnapshot(
        url: try await appDB.exportSnapshot(
          named: DatabaseDocument.exportFilename,
          in: exportDirectory
        )
      )
    }
  }

  func startExport() async {
    await prepare(failureMessage: "Could not prepare the database snapshot.") {
      exportDocument = DatabaseDocument(
        data: try await appDB.exportSnapshotData(in: exportDirectory)
      )
      isExporting = true
    }
  }

  func copyToHostDesktop() async {
    guard let hostDesktop = simulatorHostDesktop else {
      Self.log.error("Database export: SIMULATOR_HOST_HOME unset; cannot copy snapshot")
      alert(title: "Failed to Export Database", "Simulator host path unavailable.")
      return
    }
    await prepare(failureMessage: "Could not copy the database to the Mac.") {
      let destination = hostDesktop.appending(path: DatabaseDocument.exportFilename)
      try await appDB.exportSnapshot(to: destination)
      alert(title: "Database Saved", "Saved to \(destination.path)")
    }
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

  private func prepare(
    failureMessage: String,
    _ export: () async throws -> Void
  ) async {
    guard state == .idle else { return }
    state = .preparing
    defer { state = .idle }
    do {
      try await export()
    } catch {
      Self.log.caughtError("Database export: \(failureMessage)", error)
      alert(title: "Failed to Export Database", failureMessage)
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
