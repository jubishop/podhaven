// Copyright Justin Bishop, 2026

import AppTelemetry
import FactoryKit
import Foundation
import Logging
import Sentry
import SwiftUI

private final class ProbeFileManager: FileManager, @unchecked Sendable {
  override func containerURL(forSecurityApplicationGroupIdentifier groupIdentifier: String) -> URL?
  {
    URL.documentsDirectory.appendingPathComponent("widget", isDirectory: true)
  }
}

private struct ProbeCrash: MetricKitCrashReporting {
  let applicationVersion: String
  let crashMetadata: MetricKitCrashMetadata
  let exceptionType: NSNumber?
  let exceptionCode: NSNumber?
  let signal: NSNumber?
  let terminationReason: String?
  let objectiveCException: MetricKitObjectiveCException? = nil
  let callStackTreeJSON: Data
  let raw: Data

  func jsonRepresentation() -> Data { raw }
}

private struct ProbePayload: MetricKitDiagnosticReporting {
  let timeStampBegin: Date
  let timeStampEnd: Date
  let crashReports: [any MetricKitCrashReporting]
  let otherDiagnostics: [MetricKitDiagnosticRecord] = []
}

private struct ProbeMetrics: MetricKitMetricReporting {
  let foregroundExitCounts: ForegroundExitCounts? = nil
  let backgroundExitCounts: BackgroundExitCounts? = BackgroundExitCounts(
    backgroundTaskAssertionTimeout: 1
  )
  let reportingPeriod: MetricKitReportingPeriod
}

@main
struct MetricKitProbe: App {
  nonisolated private static let log = Log.as(LogSubsystem.App.main)
  private let run = ProcessInfo.processInfo.environment["PODHAVEN_METRICKIT_RUN"] ?? "missing"
  private let phase = ProcessInfo.processInfo.environment["PODHAVEN_METRICKIT_PHASE"] ?? "missing"
  // The launch phase holds this until the smoke helper kills it.
  private static var heldTask: BackgroundTask?

  init() {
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
      options.enableAutoSessionTracking = false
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
    let environment = ProcessInfo.processInfo.environment
    guard let text = environment["PODHAVEN_METRICKIT_DIAGNOSTIC"] else {
      fatalError("Missing controlled MetricKit diagnostic")
    }
    let raw = Data(text.utf8)
    let tree: Data
    let object: [String: Any]
    do {
      guard let decoded = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
        let callStackTree = decoded["callStackTree"]
      else { fatalError("Controlled MetricKit diagnostic has no call stack tree") }
      object = decoded
      tree = try JSONSerialization.data(withJSONObject: callStackTree)
    } catch {
      fatalError("Unable to read controlled MetricKit diagnostic: \(error)")
    }
    guard let meta = object["diagnosticMetaData"] as? [String: Any],
      let version = meta["appVersion"] as? String,
      let build = meta["appBuildVersion"] as? String,
      let osVersion = meta["osVersion"] as? String,
      let architecture = meta["platformArchitecture"] as? String,
      let deviceType = meta["deviceType"] as? String,
      let bundleIdentifier = meta["bundleIdentifier"] as? String,
      let pid = meta["pid"] as? NSNumber
    else { fatalError("Controlled MetricKit diagnostic has incomplete metadata") }
    let crash = ProbeCrash(
      applicationVersion: version,
      crashMetadata: MetricKitCrashMetadata(
        applicationBuildVersion: build,
        osVersion: osVersion,
        platformArchitecture: architecture,
        deviceType: deviceType,
        bundleIdentifier: bundleIdentifier,
        pid: pid.int32Value
      ),
      exceptionType: meta["exceptionType"] as? NSNumber,
      exceptionCode: meta["exceptionCode"] as? NSNumber,
      signal: meta["signal"] as? NSNumber,
      terminationReason: meta["terminationReason"] as? String,
      callStackTreeJSON: tree,
      raw: raw
    )
    let end = Date()
    let monitor = MetricKitMonitor()
    monitor.receive(
      ProbePayload(
        timeStampBegin: end.addingTimeInterval(-60),
        timeStampEnd: end,
        crashReports: [crash]
      )
    )
    monitor.receive(
      ProbeMetrics(
        reportingPeriod: MetricKitReportingPeriod(
          begin: end.addingTimeInterval(-3_600),
          end: end,
          latestApplicationVersion: version,
          applicationBuildVersion: build,
          includesMultipleApplicationVersions: false
        )
      )
    )
    log.debug("controlled MetricKit delivery complete")
  }
}
