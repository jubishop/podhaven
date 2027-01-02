// Copyright Justin Bishop, 2026

import AppTelemetry
import FactoryKit
import Foundation
import Logging
import Observation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Sentry
import SwiftUI
import Testing
import UserNotifications

@testable import PodHaven

@Suite("of AppLauncher tests", .container, .timeLimit(.minutes(5)))
struct AppLauncherTests {
  @Test("the initial Sentry scope names the log session and holds no attachments")
  func initialSentryScope() async throws {
    let options = Options()
    AppLauncher.telemetryHooks.configureOptions(options)
    let capture = try SentryEnvelopeCapture(options: options)
    _ = capture.client.capture(event: Event(level: .error), scope: options.initialScope(Scope()))

    let items = try await capture.items()
    #expect(items.map(\.type) == ["event"])
    let item = try #require(items.first)
    let event = try #require(JSONSerialization.jsonObject(with: item.data) as? [String: Any])
    let tags = event["tags"] as? [String: String]
    #expect(tags?["log-session-id"] == FileLogHandler.sessionID)
  }

  @Test("telemetry identifies the build and keeps recovered hangs")
  func telemetryConfiguration() async {
    let device = UUID()
    await identifyDevice(as: device)
    let configuration = AppLauncher.telemetryConfiguration

    #expect(
      configuration.release
        == "\(AppInfo.bundleIdentifier)@\(AppInfo.version)+\(AppInfo.buildNumber)"
    )
    #expect(configuration.build == AppInfo.buildNumber)
    #expect(configuration.gitCommit == AppInfo.gitCommitHash)
    #expect(configuration.environment == .release(AppInfo.environment.rawValue))
    #expect(configuration.userID == device.uuidString)
    #expect(configuration.hangReporting == .all)
  }

  @Test("hang tracking times the main run loop's work, not display-link callbacks")
  func hangTrackingFrameSource() {
    let options = Options()
    AppLauncher.telemetryHooks.configureOptions(options)

    #expect(options.experimental.enableUIUpdateLinkFramesTracking)
  }

  @Test("telemetry hooks attach the recent logs and drop disk-write diagnostics")
  func telemetryHooks() throws {
    let hooks = AppLauncher.telemetryHooks
    let attachments = hooks.attachments()
    #expect(
      attachments.map(\.filename) == ["recent-log.ndjson", "recent-widget-log.ndjson"]
    )
    #expect(
      attachments.map(\.path) == [
        AppInfo.recentLogFileURL.path, WidgetInfo.recentLogFileURL.path,
      ]
    )

    let event = Event(level: .error)
    let hang = Exception(value: "controlled recovered hang", type: "App Hang Fully Blocked")
    hang.mechanism = Mechanism(type: "AppHang")
    event.exceptions = [hang]
    #expect(hooks.processEvent(event) === event)
    #expect(event.context?["recent_log_files"] != nil)
    #expect(event.context?["podcast_detail_performance"] != nil)

    let diskWrite = Exception(value: "disk write", type: "MXDiskWriteException")
    diskWrite.mechanism = Mechanism(type: "mx_disk_write_exception")
    event.exceptions = [diskWrite]
    #expect(hooks.processEvent(event) == nil)
  }

  @Test("an event's recent log holds what was logged before it while the writer lags")
  func eventAttachesQueuedLogRecords() throws {
    let hooks = AppLauncher.telemetryHooks
    let backlog = try FileLogBacklog.queue()

    let event = try #require(hooks.processEvent(Event(level: .error)))
    let path = try #require(hooks.attachments().first?.path)
    let log = try String(contentsOfFile: path, encoding: .utf8)

    #expect(log.contains(backlog.oldest))
    #expect(log.contains(backlog.newest))
    #expect(Self.recentLogFlushed(event) == true)
  }

  @Test("feedback's app logs hold what was logged before it while the writers lag")
  @MainActor func feedbackAttachesQueuedLogRecords() throws {
    let viewModel = FeedbackFormViewModel()
    viewModel.message = "Playback stopped."
    let backlog = try FileLogBacklog.queue()

    #expect(viewModel.sendFeedback() == .queued)
    let logs = try [AppInfo.logFileURL, AppInfo.recentLogFileURL]
      .map { try String(contentsOf: $0, encoding: .utf8) }

    #expect(logs.allSatisfy { $0.contains(backlog.oldest) && $0.contains(backlog.newest) })
  }

  @Test("a writer that can't catch up lets the event go, marked as missing records")
  func stuckLogWriterReleasesEvent() throws {
    let container = Container.shared
    let hooks = AppLauncher.telemetryHooks
    let flushed = ThreadSafe<Bool?>(nil)
    var handler = try #require(
      AppLauncher.fileLogHandlers(label: "PodHaven/StuckWriter").last as? FileLogHandler
    )
    // This runs on the writer's own queue, which can save nothing until it returns.
    handler.metadataProvider = .init {
      Container.$shared.withValue(container) {
        if let event = hooks.processEvent(Event(level: .error)) {
          flushed(Self.recentLogFlushed(event))
        }
      }
      return [:]
    }
    handler.log(event: FileLogBacklog.event("occupies the writer"))
    FileLogHandler.flush(fileURL: AppInfo.recentLogFileURL)

    #expect(flushed() == false)
  }

  @Test("once reports are on again, an event says when the logs it attaches start")
  @MainActor func eventNamesStartOfAttachedLogs() throws {
    let hooks = AppLauncher.telemetryHooks
    let settings = SettingsViewModel()
    try FileManager.default.createDirectory(
      at: AppInfo.recentLogFileURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let handler = try #require(AppLauncher.fileLogHandlers(label: "PodHaven/AttachedLogs").last)
    let turnedOn = Date(timeIntervalSince1970: 1_798_000_000)
    Container.shared.fakeDate().freeze(at: turnedOn.addingTimeInterval(-1))
    settings.sendsProblemReports = false
    handler.log(event: FileLogBacklog.event("logged while off"))
    Container.shared.fakeDate().freeze(at: turnedOn)
    settings.sendsProblemReports = true
    handler.log(event: FileLogBacklog.event("logged once on"))

    let event = try #require(hooks.processEvent(Event(level: .error)))
    let log = String(decoding: try #require(hooks.attachments().first?.data), as: UTF8.self)

    #expect(!log.contains("logged while off"))
    #expect(log.contains("logged once on"))
    let files = event.context?["recent_log_files"]
    #expect(files?["attachedSince"] as? String == "2026-12-23T04:26:40.000Z")
  }

  private static func recentLogFlushed(_ event: Event) -> Bool? {
    let files = event.context?["recent_log_files"]
    return (files?["app"] as? [String: Any])?["flushed"] as? Bool
  }

  @Test("launch removes retired chart diagnostic storage and keeps recent logs")
  @MainActor func launchRemovesRetiredChartStorage() throws {
    let fileManager = try #require(Container.shared.fileManager() as? FakeFileManager)
    let logDirectory = AppInfo.recentLogFileURL.deletingLastPathComponent()
    let retired = [
      logDirectory.appendingPathComponent("chart-progress/session.bin"),
      logDirectory.appendingPathComponent("chart-progress.ndjson"),
    ]
    for file in retired + [AppInfo.recentLogFileURL] {
      try fileManager.writeDataSynchronously(Data("evidence".utf8), to: file)
    }

    Container.shared.appLauncher().bootstrap(didFinishLaunchingAt: .now)
    Container.shared.appLauncher().bootstrap(didFinishLaunchingAt: .now)

    #expect(retired.allSatisfy { !fileManager.fileExists(at: $0) })
    #expect(fileManager.fileExists(at: AppInfo.recentLogFileURL))
  }

  @Test("a launch before the first unlock quits before it changes any file")
  @MainActor func launchBeforeFirstUnlock() throws {
    let launch = try LockedLaunch(CocoaError(.fileReadNoPermission))

    Container.shared.appLauncher().bootstrap(didFinishLaunchingAt: .now)

    #expect(launch.quitCount() == 1)
    #expect(launch.changedFiles == false)
  }

  @Test("a launch on a locked phone goes on once its library is readable")
  @MainActor func launchLockedAfterFirstUnlock() throws {
    let launch = try LockedLaunch(nil)

    Container.shared.appLauncher().bootstrap(didFinishLaunchingAt: .now)

    #expect(launch.quitCount() == 0)
    #expect(launch.changedFiles)
  }

  @Test(
    "a launch goes on when its library is missing or damaged rather than locked",
    arguments: [CocoaError.Code.fileReadNoSuchFile, .fileReadCorruptFile]
  )
  @MainActor func launchWithoutUsableLibrary(code: CocoaError.Code) throws {
    let launch = try LockedLaunch(CocoaError(code))

    Container.shared.appLauncher().bootstrap(didFinishLaunchingAt: .now)

    #expect(launch.quitCount() == 0)
  }

  @Test("a launch on an unlocked phone goes on to report a library it may not read")
  @MainActor func launchUnlockedWithDeniedLibrary() throws {
    let launch = try LockedLaunch(CocoaError(.fileReadNoPermission))
    launch.application.isProtectedDataAvailable = true

    Container.shared.appLauncher().bootstrap(didFinishLaunchingAt: .now)

    #expect(launch.quitCount() == 0)
  }

  @MainActor private struct LockedLaunch {
    let application: FakeApplication
    let quitCount = ThreadSafe(0)
    private let fileManager: FakeFileManager
    // Every launch that goes on removes this file.
    private let retired = AppInfo.recentLogFileURL.deletingLastPathComponent()
      .appendingPathComponent("chart-progress.ndjson")

    init(_ libraryError: CocoaError?) throws {
      application = try #require(Container.shared.uiApplication() as? FakeApplication)
      application.isProtectedDataAvailable = false
      fileManager = try #require(Container.shared.fileManager() as? FakeFileManager)
      try fileManager.writeDataSynchronously(Data("evidence".utf8), to: retired)
      try fileManager.writeDataSynchronously(Data("library".utf8), to: AppDB.onDiskURL)
      if let libraryError {
        fileManager.setReadAccessError(libraryError, for: AppDB.onDiskURL)
      }
      let quitCount = quitCount
      Container.shared.exitProcess.context(.test) { { quitCount { $0 += 1 } } }
    }

    var changedFiles: Bool { !fileManager.fileExists(at: retired) }
  }

  // A hang stored by a version that didn't use Telemetry has its release but no build.
  @Test(
    "an outgoing event has the build its release names, and otherwise this app's",
    arguments: [("com.example.app@1.0+7", "7"), ("com.example.app@1.0+7", nil), (nil, nil)]
  )
  func outgoingEventBuild(release: String?, build: String?) async throws {
    let options = Options()
    AppLauncher.telemetryHooks.configureOptions(options)
    options.beforeSend = AppLauncher.telemetryHooks.processEvent
    let capture = try SentryEnvelopeCapture(options: options)
    let event = Event(level: .fatal)
    event.releaseName = release
    event.dist = build
    _ = capture.client.capture(event: event, scope: Scope())

    let item = try #require(
      try await capture.items().first { $0.header["type"] as? String == "event" }
    )
    let json = try #require(JSONSerialization.jsonObject(with: item.data) as? [String: Any])
    #expect(json["dist"] as? String == (release == nil ? AppInfo.buildNumber : "7"))
  }

  // Telemetry's hook sees no user on a report of an earlier launch.
  @Test("a report without a user names this device", arguments: [nil, "another-user"])
  func reportUser(user: String?) async throws {
    let device = UUID()
    await identifyDevice(as: device)
    let event = Event(level: .warning)
    event.user = user.map { User(userId: $0) }
    let sent = try #require(AppLauncher.telemetryHooks.processEvent(event))
    #expect(sent.user?.userId == user ?? device.uuidString)
  }

  @Test("telemetry and a report without a user name none without a device identifier")
  func missingDeviceIdentifier() async throws {
    await identifyDevice(as: nil)
    #expect(AppLauncher.telemetryConfiguration.userID == nil)
    let sent = try #require(AppLauncher.telemetryHooks.processEvent(Event(level: .warning)))
    #expect(sent.user == nil)
  }

  @MainActor private func identifyDevice(as identifier: UUID?) {
    Container.shared.uiDevice.register { FakeDevice(identifierForVendor: identifier) }
    AppInfo.initializeEnvironment()
  }

  @Test("outgoing feedback preserves full logs and photos alongside recent tails")
  @MainActor func outgoingFeedbackAttachments() async throws {
    let files = [
      AppInfo.recentLogFileURL, WidgetInfo.recentLogFileURL, AppInfo.logFileURL,
      WidgetInfo.logFileURL,
    ]
    let content = Data("{\"message\":\"feedback fixture\"}\n".utf8)
    for file in files {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      try content.write(to: file)
    }
    let options = Options()
    AppLauncher.telemetryHooks.configureOptions(options)
    let capture = try SentryEnvelopeCapture(options: options)
    let scope = options.initialScope(Scope())
    let photo = Data([1, 2, 3])
    SentryHelpers.captureFeedback { capture.client.capture(feedback: $0, scope: scope) }
    let form = FeedbackFormViewModel()
    form.message = "controlled feedback"
    form.photoData.new([photo])
    #expect(form.sendFeedback() == .queued)
    let items = try await capture.items()
    let attachments = items.filter { $0.header["type"] as? String == "attachment" }
    #expect(
      attachments.compactMap { $0.header["filename"] as? String }.sorted()
        == [
          "recent-log.ndjson", "recent-widget-log.ndjson", "log.ndjson", "widget-log.ndjson",
          "screenshot.jpg",
        ]
        .sorted()
    )
    #expect(
      attachments.first { $0.header["filename"] as? String == "screenshot.jpg" }?.data == photo
    )
  }

  @Test("playback startup records a completed operation for each startup step")
  func playbackStartupRecordsOperations() async {
    let launcher = Container.shared.appLauncher()

    let captured = await LogCapture.withSink { sink in
      await launcher.prepareForPlayback()
      return sink.captured()
    }

    let operations = Dictionary(
      grouping: captured.filter { $0.metadata["operationKind"]?.hasPrefix("startup.") == true },
      by: { $0.metadata["operationKind"] ?? "" }
    )
    .mapValues { records in records.map { $0.metadata["operationState"] ?? "" } }
    #expect(
      operations == [
        "startup.stateManager": ["started", "completed"],
        "startup.playManager": ["started", "completed"],
        "startup.widgetSnapshotWriter": ["started", "completed"],
        "startup.cacheManager": ["started", "completed"],
      ]
    )
  }

  @Test("foreground startup finishes before the notification status arrives")
  func foregroundStartupPrecedesNotificationStatus() async throws {
    AppInfo.environment = .macDev
    let center = Container.shared.fakeUserNotificationCenter()
    let manager = Container.shared.userNotificationManager()
    let launcher = Container.shared.appLauncher()
    center.setAuthorizationStatus(.authorized)
    center.authorizationStatusHold.hold()
    defer { center.authorizationStatusHold.release() }

    let startup = Task { await launcher.prepareForForeground() }
    try await startup.valueUnlessCancelled()

    let (changes, continuation) = AsyncStream.makeStream(of: Void.self)
    withObservationTracking {
      #expect(!manager.isAuthorized)
    } onChange: {
      continuation.finish()
    }
    try await center.authorizationStatusHold.awaitParked()
    center.authorizationStatusHold.release()
    for await _ in changes {}
    #expect(manager.isAuthorized)
  }

  @Test("background playback startup caches episodes queued without a foreground")
  func playbackStartupCachesQueuedEpisodes() async throws {
    let podcastEpisode = try await Create.podcastEpisode()

    await Container.shared.appLauncher().prepareForPlayback()

    try await CacheHelpers.unshiftToQueue(podcastEpisode.id)
  }

  @Test("background routine app logs format on the writer instead of the main thread")
  @MainActor func backgroundRoutineFormattingUsesWorker() throws {
    Container.shared.sharedState().$scenePhase.new(.background)
    let formattedOnMain = ThreadSafe<[Bool]>([])
    let files = [AppInfo.logFileURL, AppInfo.recentLogFileURL]
    for file in files {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
    }
    for var handler in AppLauncher.fileLogHandlers(label: "PodHaven/BackgroundTest") {
      handler.metadataProvider = .init {
        formattedOnMain { $0.append(Thread.isMainThread) }
        return [:]
      }
      handler.log(
        event: LogEvent(
          level: .debug,
          message: "routine background work",
          metadata: nil,
          source: "PodHavenTests",
          file: #fileID,
          function: #function,
          line: #line
        )
      )
    }
    FileLogHandler.flush()
    #expect(formattedOnMain().count == 2)
    #expect(formattedOnMain().allSatisfy { !$0 })
  }
}
