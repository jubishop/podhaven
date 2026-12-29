// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Testing

@testable import PodHaven

@Suite("of DatabaseExportViewModel tests", .container, .timeLimit(.minutes(5)))
@MainActor final class DatabaseExportViewModelTests {
  @DynamicInjected(\.alert) private var alert
  @DynamicInjected(\.databaseExportViewModel) private var viewModel
  @DynamicInjected(\.simulatorHostDesktop) private var simulatorHostDesktop

  private static let sqliteHeader = Data("SQLite format 3\0".utf8)

  // MARK: - iPhone and iPad

  @Test("startSharing opens the share sheet with a finished snapshot")
  func startSharing() async throws {
    await viewModel.startSharing()

    let snapshot = try #require(viewModel.sharedSnapshot)
    #expect(snapshot.url.lastPathComponent == DatabaseDocument.exportFilename)
    #expect(try Data(contentsOf: snapshot.url).starts(with: Self.sqliteHeader))
    #expect(viewModel.state == .idle)
    #expect(alert.config == nil)
  }

  @Test("a tap while a snapshot is being prepared starts no second one")
  func startSharingWhilePreparing() async throws {
    let viewModel = viewModel
    let first = Task { await viewModel.startSharing() }
    let second = Task {
      await viewModel.startSharing()
      return (state: viewModel.state, hasSnapshot: viewModel.sharedSnapshot != nil)
    }

    let afterSecond = try await second.valueUnlessCancelled()
    #expect(afterSecond.state == .preparing)
    #expect(!afterSecond.hasSnapshot)

    try await first.valueUnlessCancelled()
    #expect(viewModel.sharedSnapshot != nil)
    #expect(alert.config == nil)
  }

  @Test("startSharing alerts and opens no share sheet when the snapshot fails")
  func startSharingFailure() async throws {
    let occupied = TestFiles.uniqueURL()
    try Data().write(to: occupied)
    Container.shared.databaseExportDirectory.context(.test) { occupied }

    await viewModel.startSharing()

    #expect(viewModel.sharedSnapshot == nil)
    #expect(viewModel.state == .idle)
    #expect(alert.config?.title == "Failed to Export Database")
  }

  // MARK: - My Mac

  @Test("startExport snapshots the database and presents the exporter")
  func startExport() async throws {
    await viewModel.startExport()

    let document = try #require(viewModel.exportDocument)
    #expect(document.data.starts(with: Self.sqliteHeader))
    #expect(viewModel.isExporting)
    #expect(alert.config == nil)
  }

  @Test("startExport alerts and presents nothing when the snapshot fails")
  func startExportFailure() async throws {
    let occupied = TestFiles.uniqueURL()
    try Data().write(to: occupied)
    Container.shared.databaseExportDirectory.context(.test) { occupied }

    await viewModel.startExport()

    #expect(viewModel.exportDocument == nil)
    #expect(!viewModel.isExporting)
    #expect(alert.config?.title == "Failed to Export Database")
  }

  @Test("completeExport clears the document without alerting after a successful export")
  func completeExportSuccess() async {
    await viewModel.startExport()

    viewModel.completeExport(.success(TestFiles.uniqueURL()))

    #expect(viewModel.exportDocument == nil)
    #expect(alert.config == nil)
  }

  @Test("completeExport clears the document without alerting when the user cancels")
  func completeExportCancelled() async {
    await viewModel.startExport()

    viewModel.completeExport(
      .failure(NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    )

    #expect(viewModel.exportDocument == nil)
    #expect(alert.config == nil)
  }

  @Test("completeExport clears the document and alerts when writing the export fails")
  func completeExportFailure() async {
    await viewModel.startExport()

    viewModel.completeExport(.failure(CocoaError(.fileWriteNoPermission)))

    #expect(viewModel.exportDocument == nil)
    #expect(alert.config?.title == "Failed to Export Database")
  }

  // MARK: - Simulator

  @Test("copyToHostDesktop writes a database snapshot to the host Desktop and confirms it")
  func copyToHostDesktop() async throws {
    let desktop = try #require(simulatorHostDesktop)
    try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)

    await viewModel.copyToHostDesktop()

    let copy = desktop.appending(path: DatabaseDocument.exportFilename)
    #expect(try Data(contentsOf: copy).starts(with: Self.sqliteHeader))
    #expect(alert.config?.title == "Database Saved")
  }

  @Test("copyToHostDesktop alerts when the Simulator host path is unavailable")
  func copyToHostDesktopWithoutHost() async {
    Container.shared.simulatorHostDesktop.context(.test) { nil }

    await viewModel.copyToHostDesktop()

    #expect(alert.config?.title == "Failed to Export Database")
  }

  @Test("copyToHostDesktop alerts when it can't write to the host Desktop")
  func copyToHostDesktopFailure() async throws {
    let desktop = try #require(simulatorHostDesktop)

    await viewModel.copyToHostDesktop()

    #expect(!FileManager.default.fileExists(atPath: desktop.path))
    #expect(alert.config?.title == "Failed to Export Database")
  }
}
