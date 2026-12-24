// Copyright Justin Bishop, 2026

import AVFoundation
import AppTelemetry
import FactoryKit
import Intents
import Logging
import MetricKit
import Sentry
import SwiftUI
import UIKit

protocol SentryScopeConfiguring: AnyObject {
  func setTag(value: String, key: String)
  func addAttachment(_ attachment: Sentry.Attachment)
}

extension Sentry.Scope: SentryScopeConfiguring {}

extension Container {
  var appLauncher: Factory<AppLauncher> {
    Factory(self) { AppLauncher() }.scope(.cached)
  }
}

struct AppLauncher: Sendable {
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.cachePurger) private var cachePurger
  @DynamicInjected(\.embeddingProcessor) private var embeddingProcessor
  @DynamicInjected(\.publisherTranscriptProcessor) private var publisherTranscriptProcessor
  @DynamicInjected(\.transcriptionProcessor) private var transcriptionProcessor
  @DynamicInjected(\.launchTimeline) private var launchTimeline
  @DynamicInjected(\.playManager) private var playManager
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

  // MXMetricManager holds subscribers weakly, so this must outlive registration.
  private let metricKitMonitor = MetricKitMonitor()

  private let telemetry = ThreadSafe<Telemetry?>(nil)

  fileprivate init() {}

  // MARK: - Bootstrap

  @MainActor func bootstrap(didFinishLaunchingAt: Date) {
    AppInfo.initializeEnvironment()
    configureLogging(didFinishLaunchingAt: didFinishLaunchingAt)
    Self.removeRetiredChartDiagnostics()
    guard AppInfo.environment != .testing else { return }

    // Started here rather than in prepareForForeground so background-only
    // launches still capture exit metrics and memory warnings.
    MXMetricManager.shared.add(metricKitMonitor)
    Self.log.debug("Registered MetricKit subscriber")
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
      telemetry()?.setEnvironment(AppInfo.environment.rawValue)
    }

    Task(priority: taskPriority(.background)) {
      await ShareService.removeStaleSharedFiles()
    }

    refreshScheduler.register()
    cachePurger.register()
    embeddingProcessor.register()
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
      await self.telemetry()?.setEnvironment(AppInfo.environment.rawValue)
      guard AppInfo.environment != .testing else { return }

      let transcriptionAvailability = self.transcriptionAvailability
      Task(priority: self.taskPriority(.utility)) {
        await transcriptionAvailability.prepare()
      }

      await self.measureStartup("userNotificationManager") {
        await self.userNotificationManager.initialize()
      }
      if INPreferences.siriAuthorizationStatus() == .notDetermined {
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
    telemetry(Telemetry.start(Self.telemetryConfiguration, hooks: Self.telemetryHooks))
    Container.shared.appHangReportingGate().start()
    Task { await Container.shared.siriResolutionDiagnostics().captureExtensionFailures() }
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
      attachments: { recentLogAttachments + siriResolutionDiagnostics.attachments() },
      processEvent: { event in
        guard let event = eventProcessor.process(event) else { return nil }
        // Sentry gives an event without a dist this build's, even one from an earlier build, such
        // as a hang stored by a version that didn't use Telemetry. Its release still names its own.
        if let release = event.releaseName, let plus = release.lastIndex(of: "+") {
          event.dist = String(release[release.index(after: plus)...])
        }
        // The scope's user doesn't apply to a report of an earlier launch, such as a MetricKit hang, so
        // Sentry fills in its installation ID, which Telemetry would remove.
        if event.user == nil || event.user?.userId == SentrySDK.internal.sdk.installationID {
          if let device = AppInfo.deviceIdentifier {
            event.user = User(userId: device)
          } else {
            event.user = nil
          }
        }
        return event
      },
      configureOptions: { options in
        options.initialScope = { scope in
          configureInitialSentryScope(scope)
          return scope
        }
      }
    )
  }

  // Feedback carries only its own and the scope's attachments, so the scope holds the recent logs too.
  static func configureInitialSentryScope(_ scope: any SentryScopeConfiguring) {
    scope.setTag(value: FileLogHandler.sessionID, key: "log-session-id")
    for attachment in recentLogAttachments {
      scope.addAttachment(attachment)
    }
  }

  private static var recentLogAttachments: [Sentry.Attachment] {
    [
      Sentry.Attachment(
        path: AppInfo.recentLogFileURL.path,
        filename: "recent-log.ndjson",
        contentType: "application/x-ndjson"
      ),
      Sentry.Attachment(
        path: WidgetInfo.recentLogFileURL.path,
        filename: "recent-widget-log.ndjson",
        contentType: "application/x-ndjson"
      ),
    ]
  }
}
