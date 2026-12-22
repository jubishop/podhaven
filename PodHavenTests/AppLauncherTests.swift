// Copyright Justin Bishop, 2026

import AppTelemetry
import FactoryKit
import FactoryTesting
import Foundation
import Sentry
import Testing

@testable import PodHaven

@Suite("of AppLauncher tests", .container)
struct AppLauncherTests {
  private final class FakeSentryScope: SentryScopeConfiguring {
    private(set) var attachments: [Sentry.Attachment] = []
    private(set) var tags: [String: String] = [:]

    func setTag(value: String, key: String) {
      tags[key] = value
    }

    func addAttachment(_ attachment: Sentry.Attachment) {
      attachments.append(attachment)
    }
  }

  @Test("initial Sentry scope includes file-backed recent log tails")
  func initialSentryScopeIncludesRecentLogTails() {
    let scope = FakeSentryScope()
    AppLauncher.configureInitialSentryScope(scope)

    #expect(scope.tags == ["log-session-id": FileLogHandler.sessionID])
    #expect(scope.attachments.count == 2)
    #expect(
      scope.attachments.map(\.filename) == [
        "recent-log.ndjson",
        "recent-widget-log.ndjson",
      ]
    )
    #expect(
      scope.attachments.map(\.path) == [
        AppInfo.recentLogFileURL.path,
        WidgetInfo.recentLogFileURL.path,
      ]
    )
    #expect(scope.attachments.allSatisfy { $0.contentType == "application/x-ndjson" })
    #expect(scope.attachments.allSatisfy { $0.data == nil })
  }

  @Test("telemetry identifies the build and keeps recovered hangs")
  func telemetryConfiguration() {
    let configuration = AppLauncher.telemetryConfiguration

    #expect(
      configuration.release
        == "\(AppInfo.bundleIdentifier)@\(AppInfo.version)+\(AppInfo.buildNumber)"
    )
    #expect(configuration.build == AppInfo.buildNumber)
    #expect(configuration.gitCommit == AppInfo.gitCommitHash)
    #expect(configuration.environment == .release(AppInfo.environment.rawValue))
    #expect(configuration.userID == AppInfo.deviceIdentifier)
    #expect(configuration.hangReporting == .all)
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

  // Sentry stores a hang that ended a launch with its release but no build.
  @Test(
    "an outgoing event has the build its release names, and otherwise this app's",
    arguments: [("com.example.app@1.0+7", "7"), ("com.example.app@1.0+7", nil), (nil, nil)]
  )
  func outgoingEventBuild(release: String?, build: String?) async throws {
    let options = Options()
    options.dist = AppInfo.buildNumber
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

  @Test("outgoing feedback preserves full logs and photos alongside recent tails")
  func outgoingFeedbackAttachments() async throws {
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
    capture.client.capture(
      feedback: SentryFeedback(
        message: "controlled feedback",
        name: nil,
        email: nil,
        source: .custom,
        attachments: [
          Attachment(path: AppInfo.logFileURL.path, filename: "log.ndjson"),
          Attachment(path: WidgetInfo.logFileURL.path, filename: "widget-log.ndjson"),
          Attachment(data: photo, filename: "screenshot.jpg", contentType: "image/jpeg"),
        ]
      ),
      scope: scope
    )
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

  @Test("background playback startup caches episodes queued without a foreground")
  func playbackStartupCachesQueuedEpisodes() async throws {
    let podcastEpisode = try await Create.podcastEpisode()

    await Container.shared.appLauncher().prepareForPlayback()

    try await CacheHelpers.unshiftToQueue(podcastEpisode.id)
  }
}
