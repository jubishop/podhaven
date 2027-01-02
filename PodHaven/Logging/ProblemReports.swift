// Copyright Justin Bishop, 2026

import AppTelemetry
import FactoryKit
import Foundation
import Logging
import PodHavenData
import PodHavenKit

extension Container {
  var problemReports: Factory<ProblemReports> {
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
struct ProblemReports: Sendable {
  @DynamicInjected(\.appHangReportingGate) private var appHangReportingGate
  @DynamicInjected(\.dateProvider) private var dateProvider

  private var fileManager: any FileManaging { Container.shared.fileManager() }

  private static let log = Log.as(LogSubsystem.App.problemReports)

  static var choiceFileURL: URL {
    AppInfo.applicationSupportDirectory.appendingPathComponent("report-choice.json")
  }

  private let currentChoice: Broadcast<ReportChoice>
  private let telemetry = ThreadSafe<Telemetry?>(nil)

  var choice: ReportChoice { currentChoice.current }
  var isOn: Bool { choice != .off }

  fileprivate init() {
    currentChoice = Broadcast(Self.savedChoice())
  }

  // MARK: - Telemetry

  func start(_ configuration: TelemetryConfiguration, hooks: TelemetryHooks) {
    var configuration = configuration
    configuration.reportChoice = choice
    telemetry(Telemetry.start(configuration, hooks: hooks))
    appHangReportingGate.start()
  }

  @MainActor func setEnvironment(_ environment: EnvironmentType) {
    telemetry()?.setEnvironment(environment.rawValue)
  }

  // MARK: - Choice

  // Takes effect even when it can't be saved, and then lasts until the app quits.
  @MainActor func turn(on: Bool) throws {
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
