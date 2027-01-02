// Copyright Justin Bishop, 2026

import AppTelemetry
import FactoryKit
import Foundation
import Logging
import MetricKit
import PodHavenData
import PodHavenKit
import Sentry
import SwiftUI

private final class ProbeFileManager: FileManager, @unchecked Sendable {
  override func containerURL(forSecurityApplicationGroupIdentifier groupIdentifier: String) -> URL?
  {
    URL.documentsDirectory.appendingPathComponent("widget", isDirectory: true)
  }
}

@main
struct MetricKitProbe: App {
  nonisolated private static let log = Log.as(LogSubsystem.App.main)
  private let run = ProcessInfo.processInfo.environment["PODHAVEN_METRICKIT_RUN"] ?? "missing"
  private let phase = ProcessInfo.processInfo.environment["PODHAVEN_METRICKIT_PHASE"] ?? "missing"
  // The launch phase holds this until the smoke helper kills it.
  private static var heldTask: BackgroundTask?

  init() {
    Container.shared.registerAppDB()
    Container.shared.registerAppServices()
    Container.shared.fileManager.register { ProbeFileManager() }
    Container.shared.siriCatalogFile.register {
      SiriCatalogFile(url: URL.documentsDirectory.appendingPathComponent("siri-media.json"))
    }
    AppInfo.initializeEnvironment()
    do {
      try FileManager.default.createDirectory(
        at: WidgetInfo.recentLogFileURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
    } catch {
      fatalError("Unable to prepare controlled widget directory: \(error)")
    }
    LoggingSystem.bootstrap { label in
      FileLogHandler(
        label: label,
        fileURL: AppInfo.recentLogFileURL,
        maxFileSizeBytes: AppInfo.recentLogMaxFileSizeBytes,
        targetFileSizeBytes: AppInfo.recentLogTargetFileSizeBytes,
        historyPolicy: .preservePreviousSession,
        writeSynchronously: { _ in false }
      )
    }
    let timeline = Container.shared.launchTimeline()
    timeline.record(.loggingStarted)
    Self.log.debug("controlled session ready run=\(run) phase=\(phase)")
    timeline.record(.logsOpened)
    var configuration = AppLauncher.telemetryConfiguration
    configuration.environment = .release("diagnostics-issue-740")
    configuration.userID = nil
    var hooks = AppLauncher.telemetryHooks
    let configureOptions = hooks.configureOptions
    let run = run
    hooks.configureOptions = { options in
      configureOptions(options)
      options.enableMetricKit = false
      let initialScope = options.initialScope
      options.initialScope = { scope in
        let scope = initialScope(scope)
        scope.setTag(value: run, key: "diagnostic-run")
        return scope
      }
    }
    _ = Telemetry.start(configuration, hooks: hooks)
    timeline.record(.sentryStarted)
  }

  var body: some Scene {
    WindowGroup {
      Text("Controlled MetricKit crash forwarding")
        .onAppear {
          switch phase {
          case "launch":
            Self.heldTask = BackgroundTask.start(withName: "metricKitSmokeHold")
            // The smoke helper waits for this flushed record, then kills this launch with SIGKILL.
            Self.log.debug("controlled launch timeline recorded run=\(run) pid=\(getpid())")
            FileLogHandler.flush()
          case "deliver":
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Self.deliver() }
          default:
            break
          }
        }
    }
  }

  private static func deliver() {
    let monitor = Container.shared.metricKitMonitor()
    // A Simulator's own manager delivers nothing, but starting it must not fail.
    monitor.start()
    let diagnostic: DiagnosticReport = report("PODHAVEN_METRICKIT_DIAGNOSTIC")
    monitor.receive(diagnostic)
    let metrics: MetricReport = report("PODHAVEN_METRICKIT_METRICS")
    monitor.receive(metrics)
    log.debug("controlled MetricKit delivery complete")
  }

  private static func report<Report: Decodable>(_ name: String) -> Report {
    guard let json = ProcessInfo.processInfo.environment[name] else {
      fatalError("Missing controlled MetricKit report \(name)")
    }
    do {
      return try JSONDecoder().decode(Report.self, from: Data(json.utf8))
    } catch {
      fatalError("Unable to read controlled MetricKit report \(name): \(error)")
    }
  }
}
