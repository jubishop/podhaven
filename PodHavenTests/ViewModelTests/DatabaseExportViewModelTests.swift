// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKitTesting
import SwiftUI
import Testing

@testable import PodHaven

@Suite("of DatabaseExportViewModel tests", .container, .timeLimit(.minutes(5)))
@MainActor final class DatabaseExportViewModelTests {
  @DynamicInjected(\.alert) private var alert
  @DynamicInjected(\.databaseExportViewModel) private var viewModel
  @DynamicInjected(\.sheet) private var sheet
  @DynamicInjected(\.simulatorHostDesktop) private var simulatorHostDesktop

  private static let sqliteHeader = Data("SQLite format 3\0".utf8)

  // MARK: - iPhone and iPad

  @Test("startSharing opens the share sheet with a finished snapshot")
  func startSharing() async throws {
    await viewModel.startSharing()

    let snapshot = try #require(viewModel.sharedSnapshot)
    #expect(snapshot.url.lastPathComponent == DatabaseExportViewModel.exportFilename)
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

  @Test("removeSnapshot removes the shared file and allows another share")
  func removeSharedSnapshot() async throws {
    await viewModel.startSharing()
    let first = try #require(viewModel.sharedSnapshot)

    viewModel.sharedSnapshot = nil
    await viewModel.removeSnapshot()

    #expect(!FileManager.default.fileExists(atPath: first.url.path))
    #expect(viewModel.state == .idle)

    await viewModel.startSharing()

    let second = try #require(viewModel.sharedSnapshot)
    #expect(try Data(contentsOf: second.url).starts(with: Self.sqliteHeader))
    #expect(alert.config == nil)
  }

  @Test("the share sheet waits for another open sheet to close")
  func startSharingWithSheetOpen() async throws {
    sheet(id: "editor") { Text("editor") }

    await viewModel.startSharing()

    #expect(viewModel.sharedSnapshot == nil)

    sheet.dismiss()

    let snapshot = try #require(viewModel.sharedSnapshot)
    #expect(FileManager.default.fileExists(atPath: snapshot.url.path))
  }

  @Test("the share sheet waits for an open alert to close")
  func startSharingWithAlertOpen() async throws {
    alert("unread")

    await viewModel.startSharing()

    #expect(viewModel.sharedSnapshot == nil)

    alert.config = nil

    let snapshot = try #require(viewModel.sharedSnapshot)
    #expect(FileManager.default.fileExists(atPath: snapshot.url.path))
  }

  // MARK: - My Mac

  @Test("startExport snapshots the database and presents the file mover")
  func startExport() async throws {
    await viewModel.startExport()

    let file = try #require(viewModel.exportedFile)
    #expect(file.lastPathComponent == DatabaseExportViewModel.exportFilename)
    #expect(try Data(contentsOf: file).starts(with: Self.sqliteHeader))
    #expect(viewModel.isExporting)
    #expect(alert.config == nil)
  }

  @Test("the file mover waits for another open sheet to close")
  func startExportWithSheetOpen() async {
    sheet(id: "editor") { Text("editor") }

    await viewModel.startExport()

    #expect(!viewModel.isExporting)

    sheet.dismiss()

    #expect(viewModel.isExporting)
  }

  @Test("the file mover waits for an open alert to close")
  func startExportWithAlertOpen() async {
    alert("unread")

    await viewModel.startExport()

    #expect(!viewModel.isExporting)

    alert.config = nil

    #expect(viewModel.isExporting)
  }

  @Test("the file mover stays closed once another sheet has ended its export")
  func removeSnapshotWithSheetOpen() async {
    await viewModel.startExport()
    sheet(id: "editor") { Text("editor") }

    await viewModel.removeSnapshot()
    sheet.dismiss()

    #expect(!viewModel.isExporting)
  }

  @Test("startExport alerts and presents nothing when the snapshot fails")
  func startExportFailure() async throws {
    let occupied = TestFiles.uniqueURL()
    try Data().write(to: occupied)
    Container.shared.databaseExportDirectory.context(.test) { occupied }

    await viewModel.startExport()

    #expect(viewModel.exportedFile == nil)
    #expect(!viewModel.isExporting)
    #expect(alert.config?.title == "Failed to Export Database")
  }

  @Test("completeExport forgets the file without alerting after a successful export")
  func completeExportSuccess() async throws {
    await viewModel.startExport()
    let file = try #require(viewModel.exportedFile)
    let destination = TestFiles.uniqueURL()
    try FileManager.default.moveItem(at: file, to: destination)

    await viewModel.completeExport(.success(destination))

    #expect(viewModel.exportedFile == nil)
    #expect(FileManager.default.fileExists(atPath: destination.path))
    #expect(alert.config == nil)
  }

  @Test("removeSnapshot removes the file without alerting when the user cancels the export")
  func cancelExport() async throws {
    await viewModel.startExport()
    let file = try #require(viewModel.exportedFile)

    await viewModel.removeSnapshot()

    #expect(viewModel.exportedFile == nil)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(alert.config == nil)
  }

  @Test("completeExport removes the file and alerts when moving it fails")
  func completeExportFailure() async throws {
    await viewModel.startExport()
    let file = try #require(viewModel.exportedFile)

    await viewModel.completeExport(.failure(CocoaError(.fileWriteNoPermission)))

    #expect(viewModel.exportedFile == nil)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(alert.config?.title == "Failed to Export Database")
  }

  @Test(
    "a full disk is named as the reason the export failed",
    arguments: [DatabaseError(resultCode: .SQLITE_FULL), CocoaError(.fileWriteOutOfSpace)]
      as [any Error]
  )
  func completeExportOutOfStorage(error: any Error) async {
    await viewModel.startExport()

    await viewModel.completeExport(.failure(error))

    #expect(alert.config?.title == "Not Enough Storage")
  }

  // MARK: - Simulator

  @Test("copyToHostDesktop writes a database snapshot to the host Desktop and confirms it")
  func copyToHostDesktop() async throws {
    let desktop = try #require(simulatorHostDesktop)
    try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)

    await viewModel.copyToHostDesktop()

    let copy = desktop.appending(path: DatabaseExportViewModel.exportFilename)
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
