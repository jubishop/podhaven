// Copyright Justin Bishop, 2026

public import FactoryKit
import Foundation
import Logging
public import PodHavenKit
public import Sentry

extension Container {
  package var siriDiagnosticCapture: Factory<@Sendable (Sentry.Event) -> Void> {
    Factory(self) { { event in SentrySDK.capture(event: event) } }
  }

  public var siriResolutionDiagnostics: Factory<SiriResolutionDiagnostics> {
    Factory(self) { SiriResolutionDiagnostics() }.scope(.cached)
  }
}

public struct SiriResolutionDiagnostics: Sendable {
  @DynamicInjected(\.siriDiagnosticCapture) private var capture
  @DynamicInjected(\.problemReports) private var problemReports
  private let journal: SiriResolutionJournal
  private let extensionJournal: SiriResolutionJournal
  private let lastCapture = ThreadSafe<[String: Date]>([:])
  private static let log = Log.as(LogSubsystem.Siri.resolutionDiagnostics)

  fileprivate init() {
    let directory = Container.shared.siriCatalogFile().url.deletingLastPathComponent()
    journal = SiriResolutionJournal(
      url: directory.appendingPathComponent(SiriAppGroupFile.appResolutions.rawValue),
      sessionID: FileLogHandler.sessionID,
      version: AppInfo.version,
      build: AppInfo.buildNumber,
      commit: AppInfo.gitCommitHash,
      process: "app"
    )
    extensionJournal = SiriResolutionJournal(
      url: directory.appendingPathComponent(SiriAppGroupFile.extensionResolutions.rawValue),
      sessionID: FileLogHandler.sessionID,
      version: AppInfo.version,
      build: AppInfo.buildNumber,
      commit: AppInfo.gitCommitHash,
      process: "extension"
    )
  }

  public func record(_ summary: SiriResolutionOperation.Summary) {
    journal.record(summary)
    _ = captureIfNeeded(summary, deferred: false)
  }

  @concurrent public func captureExtensionFailures() async {
    let defaults = Container.shared.standardDefaults()
    let key = "siriReportedExtensionOperations"
    var reported = [String].load(from: defaults, forKey: key) ?? []
    for record in reportableRecords(in: extensionJournal) {
      let id = record.summary.operationID.uuidString
      guard !reported.contains(id) else { continue }
      if captureIfNeeded(record.summary, deferred: true, origin: record) {
        reported.append(id)
        reported = Array(reported.suffix(16))
        reported.store(to: defaults, forKey: key)
      }
    }
  }

  func extensionRecords() -> [SiriResolutionJournal.Record] {
    reportableRecords(in: extensionJournal)
  }

  public func attachments() -> [Sentry.Attachment] {
    let journals: [(SiriAppGroupFile, SiriResolutionJournal)] = [
      (.appResolutions, journal),
      (.extensionResolutions, extensionJournal),
    ]
    return journals.compactMap { file, journal in
      let records = reportableRecords(in: journal)
      guard !records.isEmpty else { return nil }
      let data: Data
      do { data = try JSONEncoder().encode(records) } catch {
        Self.log.caughtError("Could not encode retained Siri summaries", error)
        return nil
      }
      guard data.count <= SiriResolutionJournal.maximumBytes else { return nil }
      return Sentry.Attachment(data: data, filename: file.rawValue, contentType: "application/json")
    }
  }

  private func reportableRecords(
    in journal: SiriResolutionJournal
  ) -> [SiriResolutionJournal.Record] {
    let choice = problemReports.choice
    return journal.read().filter { choice.covers($0.summary.startedAt) }
  }

  private func captureIfNeeded(
    _ summary: SiriResolutionOperation.Summary,
    deferred: Bool,
    origin: SiriResolutionJournal.Record? = nil
  ) -> Bool {
    guard summary.phase == .finished else { return false }
    let slow = summary.totalMs >= 1_000
    let failed = !["unique", "ambiguous"].contains(summary.outcome)
    guard slow || failed else { return false }
    let category = failed ? "failed" : "slow"
    let key = deferred ? "extension-\(category)" : category
    let now = Date()
    let allowed = lastCapture { captures in
      if let last = captures[key], now.timeIntervalSince(last) < 60 { return false }
      captures[key] = now
      return true
    }
    guard allowed else { return false }
    let event = Sentry.Event(level: .warning)
    event.message = SentryMessage(formatted: "Siri catalog resolution diagnostic")
    event.fingerprint = ["siri-catalog-resolution", key]
    var tags = [
      "siri-operation-id": summary.operationID.uuidString,
      "siri-outcome": summary.outcome,
      "siri-diagnostic": key,
      "log-session-id": FileLogHandler.sessionID,
      "git-commit-hash": AppInfo.gitCommitHash,
    ]
    if let options = summary.unsupportedOptions, !options.isEmpty {
      tags["siri-unsupported-options"] = options.joined(separator: ",")
    }
    event.tags = tags
    event.context = [
      "siri_resolution": [
        "operationID": summary.operationID.uuidString,
        "deferredFromExtension": deferred,
        "observation": deferred ? "deferred_extension_upload" : "operation_completion",
        "operationSessionID": origin?.sessionID ?? FileLogHandler.sessionID,
        "operationBuild": origin?.build ?? AppInfo.buildNumber,
        "operationCommit": origin?.commit ?? AppInfo.gitCommitHash,
        "readMs": summary.readMs, "decodeMs": summary.decodeMs, "matchMs": summary.matchMs,
        "totalMs": summary.totalMs, "bytes": summary.bytes, "entries": summary.entries,
        "maxTitleBytes": summary.maxTitleBytes, "mode": summary.mode,
        "requestMode": summary.requestMode, "mediaType": summary.mediaType,
        "callbackMainThread": summary.callbackMainThread,
        "workerMainThread": summary.workerMainThread, "outcome": summary.outcome,
        "unsupportedOptions": summary.unsupportedOptions ?? [],
      ]
    ]
    capture(event)
    return true
  }
}
