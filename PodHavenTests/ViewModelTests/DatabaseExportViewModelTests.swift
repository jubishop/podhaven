// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Testing

@testable import PodHaven

@Suite("of DatabaseExportViewModel tests", .container)
@MainActor final class DatabaseExportViewModelTests {
  @DynamicInjected(\.alert) private var alert
  @DynamicInjected(\.simulatorHostDesktop) private var simulatorHostDesktop

  private static let sqliteHeader = Data("SQLite format 3\0".utf8)

  // MARK: - My Mac

  @Test("startExport snapshots the database and presents the exporter")
  func startExport() throws {
    let viewModel = DatabaseExportViewModel()

    viewModel.startExport()

    let document = try #require(viewModel.exportDocument)
    #expect(document.data.starts(with: Self.sqliteHeader))
    #expect(viewModel.isExporting)
    #expect(alert.config == nil)
  }

  @Test("startExport alerts and presents nothing when the snapshot fails")
  func startExportFailure() throws {
    let occupied = TestFiles.uniqueURL()
    try Data().write(to: occupied)
    Container.shared.databaseExportDirectory.context(.test) { occupied }
    let viewModel = DatabaseExportViewModel()

    viewModel.startExport()

    #expect(viewModel.exportDocument == nil)
    #expect(!viewModel.isExporting)
    #expect(alert.config?.title == "Failed to Export Database")
  }

  @Test("completeExport clears the document without alerting after a successful export")
  func completeExportSuccess() {
    let viewModel = DatabaseExportViewModel()
    viewModel.startExport()

    viewModel.completeExport(.success(TestFiles.uniqueURL()))

    #expect(viewModel.exportDocument == nil)
    #expect(alert.config == nil)
  }

  @Test("completeExport clears the document without alerting when the user cancels")
  func completeExportCancelled() {
    let viewModel = DatabaseExportViewModel()
    viewModel.startExport()

    viewModel.completeExport(
      .failure(NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    )

    #expect(viewModel.exportDocument == nil)
    #expect(alert.config == nil)
  }

  @Test("completeExport clears the document and alerts when writing the export fails")
  func completeExportFailure() {
    let viewModel = DatabaseExportViewModel()
    viewModel.startExport()

    viewModel.completeExport(.failure(CocoaError(.fileWriteNoPermission)))

    #expect(viewModel.exportDocument == nil)
    #expect(alert.config?.title == "Failed to Export Database")
  }

  // MARK: - Simulator

  @Test("copyToHostDesktop writes a database snapshot to the host Desktop and confirms it")
  func copyToHostDesktop() throws {
    let desktop = try #require(simulatorHostDesktop)
    try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)
    let viewModel = DatabaseExportViewModel()

    viewModel.copyToHostDesktop()

    let copy = desktop.appending(path: DatabaseDocument.exportFilename)
    #expect(try Data(contentsOf: copy).starts(with: Self.sqliteHeader))
    #expect(alert.config?.title == "Database Saved")
  }

  @Test("copyToHostDesktop alerts when the Simulator host path is unavailable")
  func copyToHostDesktopWithoutHost() {
    Container.shared.simulatorHostDesktop.context(.test) { nil }
    let viewModel = DatabaseExportViewModel()

    viewModel.copyToHostDesktop()

    #expect(alert.config?.title == "Failed to Export Database")
  }

  @Test("copyToHostDesktop alerts when it can't write to the host Desktop")
  func copyToHostDesktopFailure() throws {
    let desktop = try #require(simulatorHostDesktop)
    let viewModel = DatabaseExportViewModel()

    viewModel.copyToHostDesktop()

    #expect(!FileManager.default.fileExists(atPath: desktop.path))
    #expect(alert.config?.title == "Failed to Export Database")
  }
}
