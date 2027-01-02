// Copyright Justin Bishop, 2026

import AVFoundation
import AppTelemetry
import FactoryKit
import Intents
import Logging
import PodHavenData
import PodHavenKit
import Sentry
import SwiftUI
import UIKit

extension Container {
  var appLauncher: Factory<AppLauncher> {
    Factory(self) { AppLauncher() }.scope(.cached)
  }

  var exitProcess: Factory<@Sendable () -> Void> {
    Factory(self) { { exit(EXIT_SUCCESS) } }
  }
}

struct AppLauncher: Sendable {
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.cachePurger) private var cachePurger
  @DynamicInjected(\.embeddingModelMeasurement) private var embeddingModelMeasurement
  @DynamicInjected(\.embeddingProcessor) private var embeddingProcessor
  @DynamicInjected(\.publisherTranscriptProcessor) private var publisherTranscriptProcessor
  @DynamicInjected(\.transcriptionProcessor) private var transcriptionProcessor
  @DynamicInjected(\.launchTimeline) private var launchTimeline
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.problemReports) private var problemReports
  @DynamicInjected(\.processActivationDiagnostics) private var processActivationDiagnostics
  @DynamicInjected(\.recommendationEngine) private var recommendationEngine
  @DynamicInjected(\.refreshScheduler) private var refreshScheduler
  @DynamicInjected(\.stateManager) private var stateManager
  @DynamicInjected(\.thermalPressureMonitor) private var thermalPressureMonitor
  @DynamicInjected(\.transcriptionAvailability) private var transcriptionAvailability
  @DynamicInjected(\.widgetSnapshotWriter) private var widgetSnapshotWriter

  private var taskPriority: @Sendable (TaskPriority?) -> TaskPriority? {
    Container.shared.taskPriority()
  }
  private var userNotificationManager: UserNotificationManager {
    Container.shared.userNotificationManager()
  }

  private static let log = Log.as(LogSubsystem.App.appLauncher)
  private let prepareForPlaybackOnce = AsyncOnce()
  private let prepareForBackgroundRefreshOnce = AsyncOnce()
  private let prepareForForegroundOnce = AsyncOnce()

  fileprivate init() {}

  // MARK: - Bootstrap

  @MainActor func bootstrap(didFinishLaunchingAt: Date) {
    // Quits before logging, settings, or Sentry can replace files this launch can't read. iOS
    // launches the app again when it is next needed.
    guard !isBeforeFirstUnlock() else {
      Container.shared.exitProcess()()
      return
    }

    #if DEBUG
    let uiTestLaunch = UITestLaunch()
    uiTestLaunch?.eraseData()
    #endif
    AppInfo.initializeEnvironment()
    configureLogging(didFinishLaunchingAt: didFinishLaunchingAt)
    #if DEBUG
    uiTestLaunch?.prepare()
    #endif
    Container.shared.siriRequestDiagnostics().recordLaunch(at: didFinishLaunchingAt)
    Self.removeRetiredChartDiagnostics()
    guard AppInfo.environment != .testing else { return }

    // Started here rather than in prepareForForeground so background-only
    // launches still capture exit metrics and memory warnings.
    Container.shared.metricKitMonitor().start()
    Container.shared.memoryWarningMonitor().start()

    // Force DB initialization so schema migrations start immediately.
    Container.shared.initializeAppDB()
    launchTimeline.record(.databaseOpened)

    thermalPressureMonitor.start()

    Self.log.debug(
      """
      Initial environment is: \(AppInfo.environment), \
      state: \(UIApplication.shared.applicationState)
      """
    )
    processActivationDiagnostics.recordLaunch(
      applicationState: UIApplication.shared.applicationState,
      prewarmed: ProcessInfo.processInfo.environment["ActivePrewarm"] == "1"
    )

    // Background-only launches (Siri, AirPods intents) may never foreground,
    // so kick off finalize here too — `prepareForForeground` awaits the same
    // AsyncOnce when it runs.
    Task {
      await AppInfo.finalizeEnvironment()
      problemReports.setEnvironment(AppInfo.environment)
    }

    Task(priority: taskPriority(.background)) {
      await ShareService.removeStaleSharedFiles()
    }

    refreshScheduler.register()
    cachePurger.register()
    embeddingProcessor.register { await embeddingModelMeasurement.measure(pacer: $0) }
    Container.shared.silenceProcessor().register()
    publisherTranscriptProcessor.register()
    transcriptionProcessor.register()
    launchTimeline.record(.backgroundTasksRegistered)

    // Subscribe before audio session config so a mediaservicesd respawn during
    // launch isn't missed (Apple guidance for mediaServicesWereResetNotification).
    playManager.startStreamConsumers()

    // Must be synchronous so AirPods/lock-screen controls register before iOS
    // evaluates background-launch capability. Sync failure falls back to the
    // async retry.
    do {
      let session = Container.shared.audioSession()
      try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio, options: [])
      try session.setMode(.spokenAudio)
      CommandCenter.registerRemoteCommandHandlers()
    } catch {
      Self.log.caughtError(
        "bootstrap: synchronous audio session config failed, scheduling async retry",
        error
      )
      Task {
        // Give mediaservicesd a moment to respawn before the retry's first attempt,
        // since the sync call just confirmed it's down.
        try? await Container.shared.sleeper().sleep(for: .milliseconds(250))
        guard await PlayManager.configureAudioSession() else { return }
        CommandCenter.registerRemoteCommandHandlers()
      }
    }
    launchTimeline.record(.audioConfigured)
    launchTimeline.record(.bootstrapReturned)
  }

  // Siri and other background launches can arrive after a restart and before the first unlock.
  // Must run before the database opens: closing another handle on its file drops SQLite's locks.
  @MainActor private func isBeforeFirstUnlock() -> Bool {
    // Also false on any locked phone, whose files stay readable after the first unlock.
    guard !Container.shared.uiApplication().isProtectedDataAvailable else { return false }

    do {
      try Container.shared.fileManager().checkReadAccess(to: AppDB.onDiskURL)
      return false
    } catch {
      guard ErrorKit.isPermissionDenied(error) else { return false }
      // Logging hasn't started, so only the system log can hold this.
      Logger(label: Self.log.label, factory: OSLogHandler.init)
        .caughtError("Quitting a launch before the first unlock", error, level: .notice)
      return true
    }
  }

  // MARK: - Shared Data

  func prepareForBrowsing() {
    stateManager.start()
  }

  // MARK: - Playback

  func prepareForPlayback() async {
    await prepareForPlaybackOnce.run {
      Self.log.info("Preparing for background audio playback")
      await self.measureStartup("stateManager") { self.prepareForBrowsing() }
      await self.measureStartup("playManager") { await self.playManager.start() }
      await self.measureStartup("widgetSnapshotWriter") { self.widgetSnapshotWriter.start() }
      await self.measureStartup("cacheManager") { self.cacheManager.start() }
    }
  }

  // MARK: - Background Refresh

  func prepareForBackgroundRefresh() async {
    await prepareForBackgroundRefreshOnce.run {
      Self.log.info("Preparing for background feed refresh")
      await self.measureStartup("stateManager") { self.prepareForBrowsing() }
      await self.measureStartup("cacheManager") { self.cacheManager.start() }
    }
  }

  // MARK: - Foreground

  func prepareForForeground() async {
    await prepareForForegroundOnce.run {
      Self.log.info("Preparing for foreground")
      let operation = Log.Operation(Self.log, kind: "startup.foreground")

      await AppInfo.finalizeEnvironment()
      await self.problemReports.setEnvironment(AppInfo.environment)
      guard AppInfo.environment != .testing else { return }

      let transcriptionAvailability = self.transcriptionAvailability
      Task(priority: self.taskPriority(.utility)) {
        await transcriptionAvailability.prepare()
      }

      // iOS can take minutes to answer, and nothing on the first screen needs the status.
      Task {
        await self.measureStartup("userNotificationManager") {
          await self.userNotificationManager.initialize()
        }
      }
      if Container.shared.siriAuthorizationStatus()() == .notDetermined {
        INPreferences.requestSiriAuthorization { status in
          Self.log.info("Siri authorization status: \(status.rawValue)")
        }
      }

      Self.log.debug("Device identifier is: \(AppInfo.deviceIdentifier ?? "Unknown")")
      Self.log.debug("My device?: \(AppInfo.myDevice)")
      Self.log.debug("Final environment is: \(AppInfo.environment)")
      Self.log.debug("Build version: \(AppInfo.version) (\(AppInfo.buildNumber))")
      Self.log.debug("Git commit hash is: \(AppInfo.gitCommitHash)")

      // No-op if an intent already triggered prepareForPlayback during the cold launch.
      await self.prepareForPlayback()

      await self.measureStartup("recommendationEngine") { self.recommendationEngine.start() }
      await self.measureStartup("cachePurger") { self.cachePurger.start() }
      operation.record(.completed)
    }

    guard AppInfo.environment != .testing else { return }
    await playManager.restorePersistedEpisodeForForeground()
  }

  private func measureStartup<Result>(
    _ step: String,
    file: String = #fileID,
    function: String = #function,
    line: UInt = #line,
    _ work: () async -> Result
  ) async -> Result {
    let operation = Log.Operation(
      Self.log,
      kind: "startup.\(step)",
      file: file,
      function: function,
      line: line
    )
    let result = await work()
    operation.record(.completed)
    return result
  }

  // MARK: - Logging

  private func configureLogging(didFinishLaunchingAt: Date) {
    switch AppInfo.environment {
    case .deployed, .appStore, .testFlight:
      Self.bootstrapOSLogAndFileLog { label in
        [SentryLogHandler(label: label), CrashReportHandler(label: label)]
      }
      // Stored after swift-log bootstraps, so the timeline's logger uses its handlers.
      launchTimeline.record(.didFinishLaunching, at: didFinishLaunchingAt)
      launchTimeline.record(.loggingStarted)
      Self.log.debug("configureLogging: starting diagnostic session")
      launchTimeline.record(.logsOpened)
      FileLogHandler.flush()
      launchTimeline.record(.logsFlushed)
      startTelemetry()
      launchTimeline.record(.sentryStarted)
      Self.log.debug(
        """
        configureLogging: OSLog, FileLog, CrashReport; Sentry recent log attachments configured: \
        appLimitBytes=\(AppInfo.recentLogMaxFileSizeBytes), \
        widgetLimitBytes=\(WidgetInfo.recentLogMaxFileSizeBytes)
        """
      )
    case .simulator, .iPhoneDev, .macDev:
      Self.bootstrapOSLogAndFileLog()
      Self.log.debug("configureLogging: OSLog, FileLog")
    case .testing:
      // Skipped on purpose. Tests that need swift-log capture bootstrap a
      // capturing handler themselves; tests that don't get the default
      // stderr handler, which is fine — no test currently relies on log
      // output going to a specific destination.
      break
    }
  }

  private static func removeRetiredChartDiagnostics() {
    let logDirectory = AppInfo.recentLogFileURL.deletingLastPathComponent()
    for url in [
      logDirectory.appendingPathComponent("chart-progress", isDirectory: true),
      logDirectory.appendingPathComponent("chart-progress.ndjson"),
    ] {
      do {
        try Container.shared.fileManager().removeItem(at: url)
        log.info("Removed retired chart diagnostics at \(url.lastPathComponent)")
      } catch {
        guard !ErrorKit.isMissingFile(error) else { continue }
        log.caughtError("Could not remove retired chart diagnostics", error)
      }
    }
  }

  private static func bootstrapOSLogAndFileLog(
    extraHandlers: @escaping @Sendable (String) -> [any LogHandler] = { _ in [] }
  ) {
    LoggingSystem.bootstrap { label in
      MultiplexLogHandler(
        [OSLogHandler(label: label)] + fileLogHandlers(label: label) + extraHandlers(label)
      )
    }
  }

  static func fileLogHandlers(label: String) -> [any LogHandler] {
    [
      FileLogHandler(
        label: label,
        fileURL: AppInfo.logFileURL,
        maxFileSizeBytes: AppInfo.logMaxFileSizeBytes,
        targetFileSizeBytes: AppInfo.logTargetFileSizeBytes,
        writeSynchronously: { $0 >= .critical }
      ),
      FileLogHandler(
        label: label,
        fileURL: AppInfo.recentLogFileURL,
        maxFileSizeBytes: AppInfo.recentLogMaxFileSizeBytes,
        targetFileSizeBytes: AppInfo.recentLogTargetFileSizeBytes,
        historyPolicy: .preservePreviousSession,
        writeSynchronously: { $0 >= .critical }
      ),
    ]
  }

  // MARK: - Sentry

  private func startTelemetry() {
    problemReports.start(Self.telemetryConfiguration, hooks: Self.telemetryHooks)
    Task {
      await Container.shared.siriResolutionDiagnostics().captureExtensionFailures()
      await Container.shared.siriRequestDiagnostics().sendEarlierRequests()
    }
  }

  static var telemetryConfiguration: TelemetryConfiguration {
    TelemetryConfiguration(
      dsn:
        "https://df2c739d3207c6cbc8d0e6f965238234@o4508469263663104.ingest.us.sentry.io/4508469264711681",
      bundleID: AppInfo.bundleIdentifier,
      version: AppInfo.version,
      build: AppInfo.buildNumber,
      gitCommit: AppInfo.gitCommitHash,
      environment: .release(AppInfo.environment.rawValue),
      crashText: .keep,
      userID: AppInfo.deviceIdentifier,
      hangReporting: .all
    )
  }

  static var telemetryHooks: TelemetryHooks {
    let eventProcessor = Container.shared.sentryEventProcessor()
    let siriResolutionDiagnostics = Container.shared.siriResolutionDiagnostics()
    return TelemetryHooks(
      attachments: { reportLogAttachments + siriResolutionDiagnostics.attachments() },
      processEvent: { event in
        guard let event = eventProcessor.process(event) else { return nil }
        // Sentry gives an event without a dist this build's, even one from an earlier build, such
        // as a hang stored by a version that didn't use Telemetry. Its release still names its own.
        if let release = event.releaseName, let plus = release.lastIndex(of: "+") {
          event.dist = String(release[release.index(after: plus)...])
        }
        // The scope's user doesn't apply to a report of an earlier launch, such as a MetricKit hang.
        if event.user == nil, let device = AppInfo.deviceIdentifier {
          event.user = User(userId: device)
        }
        return event
      },
      configureOptions: { options in
        // Sentry's default hang tracking counts gaps between display-link callbacks, which include
        // the time a process launched in the background waited to be opened.
        options.experimental.enableUIUpdateLinkFramesTracking = true
        // Attachments added here would reach events too, whatever the attachments hook leaves out.
        options.initialScope = { scope in
          scope.setTag(value: FileLogHandler.sessionID, key: "log-session-id")
          return scope
        }
      }
    )
  }

  // Each file as it is when Sentry reads it.
  static var recentLogAttachments: [Sentry.Attachment] {
    recentLogs.map { file, filename in
      Sentry.Attachment(path: file.path, filename: filename, contentType: recentLogContentType)
    }
  }

  // Leaves out what was logged before someone turned reports on again.
  private static var reportLogAttachments: [Sentry.Attachment] {
    switch Container.shared.problemReports().choice {
    case .off: return []
    case .on(since: nil): return recentLogAttachments
    case .on(let since?):
      return recentLogs.compactMap { file, filename in
        do {
          return Sentry.Attachment(
            data: try FileLogHandler.records(in: file, since: since),
            filename: filename,
            contentType: recentLogContentType
          )
        } catch {
          // The widget may never have logged.
          guard !ErrorKit.isMissingFile(error) else { return nil }
          log.caughtError("Could not read \(filename) for a report", error, level: .notice)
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
}
