// Copyright Justin Bishop, 2026

public import FactoryKit
public import Foundation
import GRDB
import Logging
public import Observation
import PodHavenKit

extension Container {
  package var databaseExportDirectory: Factory<URL> {
    Factory(self) {
      FileManager.default.temporaryDirectory
        .appendingPathComponent("DatabaseExport", isDirectory: true)
    }
  }

  // One for the whole app, so that no two exports overlap in the directory above.
  @MainActor public var databaseExportViewModel: Factory<DatabaseExportViewModel> {
    Factory(self) { DatabaseExportViewModel() }.scope(.cached)
  }
}

@Observable @MainActor public final class DatabaseExportViewModel {
  @ObservationIgnored @DynamicInjected(\.alert) private var alert
  @ObservationIgnored @DynamicInjected(\.appDB) private var appDB
  @ObservationIgnored @DynamicInjected(\.databaseExportDirectory) private var exportDirectory
  @ObservationIgnored @DynamicInjected(\.sheet) private var sheet
  @ObservationIgnored @DynamicInjected(\.simulatorHostDesktop) private var simulatorHostDesktop

  package static let exportFilename = "db.sqlite"

  private static let log = Log.as(LogSubsystem.Database.appDB)

  public enum State: Sendable {
    case idle
    case preparing
    case removing
  }

  public struct SharedSnapshot: Identifiable {
    public let id = UUID()
    public let url: URL
  }

  public private(set) var state = State.idle
  public private(set) var exportedFile: URL?

  private var readyToExport = false
  private var readySnapshot: SharedSnapshot?

  // Each waits for any other sheet or alert, which presenting would close, losing what was
  // typed in the one or not yet read in the other.
  private var canPresent: Bool { sheet.config == nil && alert.config == nil }

  public var isExporting: Bool {
    get { canPresent && readyToExport }
    set { readyToExport = newValue }
  }

  public var sharedSnapshot: SharedSnapshot? {
    get { canPresent ? readySnapshot : nil }
    set { readySnapshot = newValue }
  }

  fileprivate init() {}

  public func startSharing() async {
    await prepare(failureMessage: "Could not prepare the database snapshot.") {
      sharedSnapshot = SharedSnapshot(url: try await makeSnapshot())
    }
  }

  public func startExport() async {
    await prepare(failureMessage: "Could not prepare the database snapshot.") {
      exportedFile = try await makeSnapshot()
      isExporting = true
    }
  }

  public func copyToHostDesktop() async {
    guard let hostDesktop = simulatorHostDesktop else {
      Self.log.error("Database export: SIMULATOR_HOST_HOME unset; cannot copy snapshot")
      alert(title: "Failed to Export Database", "Simulator host path unavailable.")
      return
    }
    await prepare(failureMessage: "Could not copy the database to the Mac.") {
      let destination = hostDesktop.appending(path: Self.exportFilename)
      try await appDB.exportSnapshot(to: destination)
      alert(title: "Database Saved", "Saved to \(destination.path)")
    }
  }

  public func completeExport(_ result: Result<URL, any Error>) async {
    if case .failure(let error) = result {
      report(error, message: "Could not export the database.")
    }
    await removeSnapshot()
  }

  // Once the share sheet or file mover closes, however it ended.
  public func removeSnapshot() async {
    guard state == .idle else { return }
    state = .removing
    defer { state = .idle }
    exportedFile = nil
    isExporting = false
    sharedSnapshot = nil
    await appDB.removeSnapshots(in: exportDirectory)
  }

  private func makeSnapshot() async throws -> URL {
    try await appDB.exportSnapshot(named: Self.exportFilename, in: exportDirectory)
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
      report(error, message: failureMessage)
    }
  }

  private func report(_ error: any Error, message: String) {
    Self.log.caughtError("Database export: \(message)", error)
    if Self.isOutOfStorage(error) {
      alert(
        title: "Not Enough Storage",
        "There isn't room for a copy of the database. Free up some storage, then try again."
      )
    } else {
      alert(title: "Failed to Export Database", message)
    }
  }

  private static func isOutOfStorage(_ error: any Error) -> Bool {
    switch error {
    case DatabaseError.SQLITE_FULL, CocoaError.fileWriteOutOfSpace: true
    default: false
    }
  }
}
