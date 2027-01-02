// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of LogFileExportViewModel tests", .container)
@MainActor final class LogFileExportViewModelTests {
  @DynamicInjected(\.alert) private var alert
  @DynamicInjected(\.simulatorHostDesktop) private var simulatorHostDesktop

  private static let exportFilename = "log.ndjson"
  private let logData = Data("{\"message\":\"exported\"}\n".utf8)

  private func makeViewModel(sourceURL: URL) -> LogFileExportViewModel {
    LogFileExportViewModel(
      sourceURL: sourceURL,
      exportFilename: Self.exportFilename,
      flushBeforeExport: false
    )
  }

  private func writeLogFile() throws -> URL {
    let url = TestFiles.uniqueURL()
    try logData.write(to: url)
    return url
  }

  // MARK: - My Mac

  @Test("startExport prepares the log file and presents the exporter")
  func startExport() throws {
    let viewModel = makeViewModel(sourceURL: try writeLogFile())

    viewModel.startExport()

    #expect(viewModel.exportDocument?.data == logData)
    #expect(viewModel.isExporting)
    #expect(alert.config == nil)
  }

  @Test("startExport exports an empty file when no log file exists yet")
  func startExportWithoutLogFile() {
    let viewModel = makeViewModel(sourceURL: TestFiles.uniqueURL())

    viewModel.startExport()

    #expect(viewModel.exportDocument?.data == Data())
    #expect(viewModel.isExporting)
    #expect(alert.config == nil)
  }

  @Test("startExport alerts and presents nothing when the log file can't be read")
  func startExportFailure() throws {
    let unreadable = TestFiles.uniqueURL()
    try FileManager.default.createDirectory(at: unreadable, withIntermediateDirectories: true)
    let viewModel = makeViewModel(sourceURL: unreadable)

    viewModel.startExport()

    #expect(viewModel.exportDocument == nil)
    #expect(!viewModel.isExporting)
    #expect(alert.config?.title == "Failed to Export Logs")
  }

  @Test("completeExport clears the document without alerting after a successful export")
  func completeExportSuccess() throws {
    let viewModel = makeViewModel(sourceURL: try writeLogFile())
    viewModel.startExport()

    viewModel.completeExport(.success(TestFiles.uniqueURL()))

    #expect(viewModel.exportDocument == nil)
    #expect(alert.config == nil)
  }

  @Test("completeExport clears the document without alerting when the user cancels")
  func completeExportCancelled() throws {
    let viewModel = makeViewModel(sourceURL: try writeLogFile())
    viewModel.startExport()

    viewModel.completeExport(
      .failure(NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    )

    #expect(viewModel.exportDocument == nil)
    #expect(alert.config == nil)
  }

  @Test("completeExport clears the document and alerts when writing the export fails")
  func completeExportFailure() throws {
    let viewModel = makeViewModel(sourceURL: try writeLogFile())
    viewModel.startExport()

    viewModel.completeExport(.failure(CocoaError(.fileWriteNoPermission)))

    #expect(viewModel.exportDocument == nil)
    #expect(alert.config?.title == "Failed to Export Logs")
  }

  // MARK: - Simulator

  @Test("copyToHostDesktop writes the log file to the host Desktop and confirms it")
  func copyToHostDesktop() throws {
    let desktop = try #require(simulatorHostDesktop)
    try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)
    let viewModel = makeViewModel(sourceURL: try writeLogFile())

    viewModel.copyToHostDesktop()

    let copy = desktop.appending(path: Self.exportFilename)
    #expect(try Data(contentsOf: copy) == logData)
    #expect(alert.config?.title == "Logs Saved")
  }

  @Test("copyToHostDesktop alerts when the Simulator host path is unavailable")
  func copyToHostDesktopWithoutHost() throws {
    Container.shared.simulatorHostDesktop.context(.test) { nil }
    let viewModel = makeViewModel(sourceURL: try writeLogFile())

    viewModel.copyToHostDesktop()

    #expect(alert.config?.title == "Failed to Export Logs")
  }

  @Test("copyToHostDesktop alerts when it can't write to the host Desktop")
  func copyToHostDesktopFailure() throws {
    let desktop = try #require(simulatorHostDesktop)
    let viewModel = makeViewModel(sourceURL: try writeLogFile())

    viewModel.copyToHostDesktop()

    #expect(!FileManager.default.fileExists(atPath: desktop.path))
    #expect(alert.config?.title == "Failed to Export Logs")
  }
}
