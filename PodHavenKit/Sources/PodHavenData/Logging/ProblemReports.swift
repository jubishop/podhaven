// Copyright Justin Bishop, 2026

public import AppTelemetry
public import FactoryKit
import Foundation
import Logging
import PodHavenKit
public import Sentry

extension Container {
  public var problemReports: Factory<ProblemReports> {
    Factory(self) { ProblemReports() }.scope(.cached)
  }
}

extension ReportChoice {
  // Whether what the app gathered at this time may go in a report it sends by itself.
  func covers(_ date: Date) -> Bool {
    switch self {
    case .off: false
    case .on(let since): since ?? .distantPast <= date
    }
  }
}

// What the app sends to Sentry, and the choice to turn off all of it but feedback.
public struct ProblemReports: Sendable {
  @DynamicInjected(\.appHangReportingGate) private var appHangReportingGate
  @DynamicInjected(\.dateProvider) private var dateProvider

  private var fileManager: any FileManaging { Container.shared.fileManager() }

  private static let log = Log.as(LogSubsystem.App.problemReports)

  package static var choiceFileURL: URL {
    AppInfo.applicationSupportDirectory.appendingPathComponent("report-choice.json")
  }

  private let currentChoice: Broadcast<ReportChoice>
  private let telemetry = ThreadSafe<Telemetry?>(nil)

  package var choice: ReportChoice { currentChoice.current }
  package var isOn: Bool { choice != .off }

  fileprivate init() {
    currentChoice = Broadcast(Self.savedChoice())
  }

  // MARK: - Telemetry

  public func start(_ configuration: TelemetryConfiguration, hooks: TelemetryHooks) {
    var configuration = configuration
    configuration.reportChoice = choice
    telemetry(Telemetry.start(configuration, hooks: hooks))
    appHangReportingGate.start()
  }

  @MainActor public func setEnvironment(_ environment: EnvironmentType) {
    telemetry()?.setEnvironment(environment.rawValue)
  }

  // MARK: - Recent Logs

  // Each file as it is when Sentry reads it.
  static var recentLogAttachments: [Sentry.Attachment] {
    recentLogs.map { file, filename in
      Sentry.Attachment(path: file.path, filename: filename, contentType: recentLogContentType)
    }
  }

  // What a report attaches, which leaves out what was logged before someone turned reports on again.
  public var logAttachments: [Sentry.Attachment] {
    switch choice {
    case .off: return []
    case .on(since: nil): return Self.recentLogAttachments
    case .on(let since?):
      return Self.recentLogs.compactMap { file, filename in
        do {
          return Sentry.Attachment(
            data: try FileLogHandler.records(in: file, since: since),
            filename: filename,
            contentType: Self.recentLogContentType
          )
        } catch {
          // The widget may never have logged.
          guard !ErrorKit.isMissingFile(error) else { return nil }
          Self.log.caughtError("Could not read \(filename) for a report", error, level: .notice)
          return nil
        }
      }
    }
  }

  private static let recentLogContentType = "application/x-ndjson"

  private static var recentLogs: [(file: URL, filename: String)] {
    [
      (AppInfo.recentLogFileURL, "recent-log.ndjson"),
      (WidgetInfo.recentLogFileURL, "recent-widget-log.ndjson"),
    ]
  }

  // MARK: - Choice

  // Takes effect even when it can't be saved, and then lasts until the app quits.
  @MainActor package func turn(on: Bool) throws {
    guard on != isOn else { return }
    let choice: ReportChoice = on ? .on(since: dateProvider.now) : .off
    // Sentry starts again below, and an event it sends then must already leave out older logs.
    currentChoice.new(choice)
    defer { apply(choice) }
    try save(choice)
  }

  @MainActor private func apply(_ choice: ReportChoice) {
    if let telemetry = telemetry() {
      telemetry.setReportChoice(choice)
      appHangReportingGate.start()
    }
    Self.log.info("Problem reports are \(choice == .off ? "off" : "on")")
  }

  private func save(_ choice: ReportChoice) throws {
    try fileManager.createDirectory(
      at: Self.choiceFileURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try fileManager.writeDataSynchronously(JSONEncoder().encode(choice), to: Self.choiceFileURL)
  }

  // A file rather than UserDefaults, which reads as empty before the first unlock after a restart.
  // Reports stay off for a launch that can't tell what someone chose.
  private static func savedChoice() -> ReportChoice {
    do {
      let data = try Container.shared.fileManager().readDataSynchronously(from: choiceFileURL)
      return try JSONDecoder().decode(ReportChoice.self, from: data)
    } catch {
      guard !ErrorKit.isMissingFile(error) else { return .on(since: nil) }
      log.caughtError("Could not read the problem reports choice, so reports are off", error)
      return .off
    }
  }
}
