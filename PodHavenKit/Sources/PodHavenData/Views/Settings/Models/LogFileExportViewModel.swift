// Copyright Justin Bishop, 2026

import FactoryKit
public import Foundation
import Logging
public import Observation
import PodHavenKit
public import SwiftUI
public import UniformTypeIdentifiers

@Observable @MainActor public final class LogFileExportViewModel {
  @ObservationIgnored @DynamicInjected(\.alert) private var alert
  @ObservationIgnored @DynamicInjected(\.simulatorHostDesktop) private var simulatorHostDesktop

  private static let log = Log.as(LogSubsystem.SettingsView.main)

  public let sourceURL: URL
  public let exportFilename: String
  public let flushBeforeExport: Bool

  public private(set) var exportDocument: LogFileDocument?
  public var isExporting = false

  public init(sourceURL: URL, exportFilename: String, flushBeforeExport: Bool) {
    self.sourceURL = sourceURL
    self.exportFilename = exportFilename
    self.flushBeforeExport = flushBeforeExport
  }

  public func startExport() {
    do {
      exportDocument = LogFileDocument(payload: try loadPayload())
    } catch {
      Self.log.caughtError("Log export: failed to prepare \(exportFilename)", error)
      alert(title: "Failed to Export Logs", "Could not prepare \(exportFilename).")
      return
    }
    isExporting = true
  }

  public func copyToHostDesktop() {
    guard let hostDesktop = simulatorHostDesktop else {
      Self.log.error("Log export: SIMULATOR_HOST_HOME unset; cannot copy \(exportFilename)")
      alert(title: "Failed to Export Logs", "Simulator host path unavailable.")
      return
    }
    let destination = hostDesktop.appending(path: exportFilename)
    do {
      try loadPayload().data.write(to: destination, options: .atomic)
    } catch {
      Self.log.caughtError("Log export: failed to copy \(exportFilename) to host Desktop", error)
      alert(title: "Failed to Export Logs", "Could not copy \(exportFilename) to the Mac.")
      return
    }
    alert(title: "Logs Saved", "Saved to \(destination.path)")
  }

  public func completeExport(_ result: Result<URL, any Error>) {
    exportDocument = nil
    switch result {
    case .success, .failure(CocoaError.userCancelled):
      return
    case .failure(let error):
      Self.log.caughtError("Log export: failed to write \(exportFilename)", error)
      alert(title: "Failed to Export Logs", "Could not export \(exportFilename).")
    }
  }

  private func loadPayload() throws -> LogFilePayload {
    try LogFilePayload.load(
      sourceURL: sourceURL,
      exportFilename: exportFilename,
      flushBeforeExport: flushBeforeExport
    )
  }
}

public struct LogFilePayload: Sendable {
  public let data: Data

  public static let contentType = UTType(filenameExtension: "ndjson") ?? .json
  private static let log = Log.as(LogSubsystem.SettingsView.main)

  public static func load(
    sourceURL: URL,
    exportFilename: String,
    flushBeforeExport: Bool
  ) throws -> Self {
    if flushBeforeExport {
      FileLogHandler.flush(fileURL: sourceURL)
    }

    if FileManager.default.fileExists(atPath: sourceURL.path) {
      return Self(data: try Data(contentsOf: sourceURL))
    }

    log.info("Log export: no file at \(sourceURL.path); exporting empty \(exportFilename)")
    return Self(data: Data())
  }
}

public struct LogFileDocument: FileDocument {
  public static var readableContentTypes: [UTType] { [LogFilePayload.contentType] }
  public static var writableContentTypes: [UTType] { [LogFilePayload.contentType] }

  package let data: Data

  init(payload: LogFilePayload) {
    self.data = payload.data
  }

  public init(configuration: ReadConfiguration) throws {
    self.data = configuration.file.regularFileContents ?? Data()
  }

  public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}
