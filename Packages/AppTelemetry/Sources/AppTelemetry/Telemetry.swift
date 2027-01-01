import Foundation
import OSLog
import Sentry
import Synchronization

/// Starts and configures Sentry for an app: crash, error, hang, and MetricKit reporting from release
/// builds only, under one release naming and privacy policy. The app keeps its own logging and
/// capture calls, which reach Sentry through the SDK as before.
public final class Telemetry: Sendable {
  /// What became of a feedback report.
  public enum FeedbackResult: Sendable, Equatable {
    /// Sentry has it and sends it, now or once the device is online.
    case queued
    /// This build doesn't report, so nothing was sent.
    case unavailable
  }

  // The current start of Sentry, which a change of the report choice ends, and the user ID that the
  // app last set, which the next one keeps. It is nil until the app sets one.
  private struct Run {
    var choice: ReportChoice?
    var uploads: UploadGate?
    var options: StartedOptions?
    var userID: String??
  }

  /// Whether this build reports to Sentry, which only release builds do. It does so even with reports
  /// turned off, since feedback still goes.
  public let isReporting: Bool
  private let configuration: TelemetryConfiguration
  private let hooks: TelemetryHooks
  // The current Sentry environment, which logs carry as an attribute.
  private let environment: Mutex<String>
  private let run: Mutex<Run>

  private init(_ configuration: TelemetryConfiguration, _ hooks: TelemetryHooks) {
    self.configuration = configuration
    self.hooks = hooks
    switch configuration.environment {
    case .development:
      isReporting = false
      environment = Mutex("development")
    case .release(let name):
      isReporting = true
      environment = Mutex(name)
    }
    run = Mutex(Run(choice: configuration.reportChoice))
  }

  /// Starts Sentry for a release build, and leaves it stopped for a development one. Call it once,
  /// early in launch, before anything captures.
  public static func start(
    _ configuration: TelemetryConfiguration,
    hooks: TelemetryHooks = TelemetryHooks()
  ) -> Telemetry {
    let telemetry = Telemetry(configuration, hooks)
    if telemetry.isReporting {
      telemetry.startSentry(
        configuration.reportChoice,
        deletingReportsBefore: configuration.reportChoice?.deletesReportsBefore
      )
    }
    return telemetry
  }

  /// Applies what someone chose about the app's reports, at once, and deletes what waits to be sent,
  /// other than feedback. Sentry starts again, which runs `configureOptions` again. The user and
  /// environment stay as the app last set them, but anything it has set through `SentrySDK` since
  /// launch is gone. An app must pass its choice at start too, so a debug build that didn't stops here.
  @MainActor public func setReportChoice(_ choice: ReportChoice) {
    // A release build applies the choice all the same, though Sentry, whose uploads it has no gate to
    // end, still sends what waits as it closes. Stopping would have the next launch send that crash
    // too, just when someone had turned reports off.
    assert(configuration.reportChoice != nil, "Start Telemetry with a reportChoice to change it.")
    let last = run.withLock { ($0.choice, $0.uploads, $0.options) }
    guard isReporting, choice != last.0 else { return }
    // Sentry sends what waits as it closes, so its uploads end first.
    last.1?.close()
    // Sentry always closes on the main thread, where it would wait for its uploads, some of which run
    // at background QoS. It can then still be storing something as the next start deletes what waits.
    last.2?.closeWithoutWaiting()
    // Sentry's crash handler keeps its copy of the scope for the next start's crash.
    SentrySDK.configureScope { $0.clear() }
    SentrySDK.close()
    startSentry(choice, deletingReportsBefore: .distantFuture)
    // The app's own initial scope can name the ones it started with.
    let environment = environment.withLock { $0 }
    if configuration.environment != .release(environment) { setEnvironment(environment) }
    run.withLock { run in
      if let userID = run.userID { SentrySDK.setUser(Self.user(userID)) }
    }
  }

  private func startSentry(_ choice: ReportChoice?, deletingReportsBefore end: Date?) {
    let options = options(choice ?? .on(since: nil))
    var uploads: UploadGate?
    if let choice {
      let gate = UploadGate(
        onlyFeedback: choice == .off,
        delegate: options.urlSession?.delegate ?? options.urlSessionDelegate
      )
      options.urlSession = gate.session(like: options.urlSession)
      uploads = gate
    }
    run.withLock { run in
      run.choice = choice
      run.uploads = uploads
    }
    if !options.enableAutoSessionTracking {
      Installation(cacheDirectoryPath: options.cacheDirectoryPath).deleteSessions()
    }
    if let end {
      // Sentry sends what waits as it starts, with no callback to judge its date, so the reports go
      // first. If one stays, this start sends nothing.
      do {
        try SentryFiles(cacheDirectoryPath: options.cacheDirectoryPath).deleteReports(before: end)
      } catch {
        Logger(subsystem: configuration.bundleID, category: "AppTelemetry")
          .error("Sending nothing, since a waiting report could not be deleted: \(error)")
        uploads?.close()
      }
    }
    SentrySDK.start(options: options)
    let started = StartedOptions(options)
    run.withLock { $0.options = started }
    // Started on another thread, Sentry fills in the scope later, on the main one.
    if Thread.isMainThread {
      Self.removeDeviceHash()
    } else {
      DispatchQueue.main.async { Self.removeDeviceHash() }
    }
  }

  // Sentry fills in the scope as it starts, with a hash of the device's ID. Feedback carries the
  // scope past the privacy scrub, so the hash leaves the scope itself.
  private static func removeDeviceHash() {
    SentrySDK.configureScope { scope in
      let contexts = scope.serialize()["context"] as? [String: Any]
      guard var app = contexts?["app"] as? [String: Any] else { return }
      app[TelemetryPrivacy.deviceHash] = nil
      scope.setContext(value: app, key: "app")
    }
  }

  /// Sets the opaque ID events carry as their user, or with nil, no user at all.
  public func setUser(id: String?) {
    guard isReporting else { return }
    run.withLock { run in
      run.userID = .some(id)
      SentrySDK.setUser(Self.user(id))
    }
  }

  /// Changes the environment, as when a launch learns it runs from TestFlight, for events and logs
  /// from then on. Sentry reads the app's state as it changes the scope, so this runs on the main actor.
  @MainActor public func setEnvironment(_ name: String) {
    guard isReporting else { return }
    environment.withLock { $0 = name }
    SentrySDK.configureScope { $0.setEnvironment(name) }
  }

  /// Sends a person's report as Sentry user feedback. The name and email are what they chose to
  /// give, if anything; attachments might be screenshots or logs.
  @discardableResult
  public func sendFeedback(
    _ message: String,
    name: String? = nil,
    email: String? = nil,
    attachments: [Attachment] = []
  ) -> FeedbackResult {
    guard isReporting else { return .unavailable }
    SentrySDK.capture(
      feedback: SentryFeedback(
        message: message,
        name: name,
        email: email,
        source: .custom,
        attachments: attachments
      )
    )
    return .queued
  }

  private func options(_ choice: ReportChoice) -> Options {
    let environment = environment.withLock { $0 }
    let options = Options()
    options.dsn = configuration.dsn
    options.releaseName = configuration.release
    options.environment = environment
    options.enableMetricKit = true
    // Sentry keeps 250 frames of a stack trace, and the one it flattens from a MetricKit hang's
    // call tree can run to thousands, so each MetricKit event also carries iOS's raw diagnostic,
    // which CrashText.drop takes off a crash's.
    options.enableMetricKitRawPayload = true
    // The tracker's fatal report covers a hang that ended the app, which nothing else reports.
    options.enableAppHangTracking = true
    options.enableLogs = true
    // Failed-request events would carry full URLs and repeat what the app's own logs say.
    options.enableCaptureFailedRequests = false
    // A session counts a launch and names the install, whether or not the app set a user, and no
    // callback sees it, so only an app that turns this on sends any.
    options.enableAutoSessionTracking = false
    // In an app that traces, the span of a file or a Core Data store used on the main thread holds a
    // stack, whose paths have the ID of the app's folder, and no callback sees it either.
    options.enableFileIOTracing = false
    options.enableCoreDataTracing = false
    hooks.configureOptions(options)
    if choice == .off { Self.keepOnlyFeedback(options) }

    // An initial scope the app sets runs after Telemetry's, so it adds to the commit tag and empty
    // user rather than replacing them. The dist goes on the scope because Sentry would put
    // `options.dist` on every event, even one that names an earlier build, such as a crash report
    // sent after an update. Sentry saves the scope's with a hang, for the next launch to report.
    let build = configuration.build
    let gitCommit = configuration.gitCommit
    let userID = configuration.userID
    let appScope = options.initialScope
    options.initialScope = { scope in
      scope.setDist(build)
      scope.setTag(value: gitCommit, key: "git-commit-hash")
      scope.setUser(Self.user(userID))
      return appScope(scope)
    }
    options.sendDefaultPii = false
    #if canImport(UIKit)
    options.attachScreenshot = false
    options.attachViewHierarchy = false
    options.sessionReplay.sessionSampleRate = 0
    options.sessionReplay.onErrorSampleRate = 0
    #endif
    let installation = Installation(cacheDirectoryPath: options.cacheDirectoryPath)
    Self.setBeforeSend(options, configuration, choice, installation, hooks: hooks)
    Self.setBeforeBreadcrumb(options, hooks: hooks)
    options.beforeSendSpan = TelemetryPrivacy.scrub
    options.beforeSendLog = { log in
      let environment = self.environment.withLock { $0 }
      log.setAttribute(SentryLog.Attribute(string: environment), forKey: "sentry.environment")
      return TelemetryPrivacy.scrub(log, installation)
    }
    let processMetric = options.beforeSendMetric ?? { $0 }
    options.beforeSendMetric = { metric in
      guard choice.sends(from: metric.timestamp) else { return nil }
      return processMetric(metric).map { TelemetryPrivacy.scrub($0, installation) }
    }
    return options
  }

  // Turns off everything Sentry gathers by itself, whatever the app turned on, and the breadcrumbs that
  // feedback would carry. UploadGate stops what an app captures all the same.
  private static func keepOnlyFeedback(_ options: Options) {
    options.enableCrashHandler = false
    options.enableAppHangTracking = false
    options.enableWatchdogTerminationTracking = false
    options.enableMetricKit = false
    options.experimental.metrickit.enabledDiagnosticReports = []
    options.experimental.metrickit.enabledMetricReports = []
    options.enableAutoSessionTracking = false
    options.enableAutoBreadcrumbTracking = false
    options.maxBreadcrumbs = 0
    options.enableSwizzling = false
    options.enableLogs = false
    options.enableMetrics = false
    options.tracesSampleRate = nil
    options.tracesSampler = nil
    // With no options at all, the app can still start the profiler.
    options.configureProfiling = { $0.sessionSampleRate = 0 }
    // These go along with feedback.
    options.sendClientReports = false
  }

  // Applies the report choice and the hang and crash text policies, then the app's processing and
  // attachments, then the privacy scrub. Attachments go through the hint because Sentry doesn't send a
  // scope's attachments with an event from an earlier process, such as a crash report sent on the next
  // launch. Sentry 9 passes transactions through here too, and they hold only timings, so they go
  // without the app's files.
  @diagnose(
    DeprecatedDeclaration,
    as: ignored,
    reason:
      "sentry-cocoa 9 attaches files to every event only through beforeSendWithHint; 10 adds the hint to beforeSend"
  )
  private static func setBeforeSend(
    _ options: Options,
    _ configuration: TelemetryConfiguration,
    _ choice: ReportChoice,
    _ installation: Installation,
    hooks: TelemetryHooks
  ) {
    options.beforeSendWithHint = { event, hint in
      guard choice.sends(from: event.timestamp) else { return nil }
      if configuration.hangReporting == .fatalOnly, isRecoveredHang(event) { return nil }
      if configuration.crashText == .drop { TelemetryPrivacy.dropCrashText(from: event, hint) }
      // Sentry fills in its installation ID where it finds no user, before this. The app's hook would
      // take it for a user of the app's.
      if let id = event.user?.userId, installation.isID(id) { event.user = nil }
      guard let event = hooks.processEvent(event) else { return nil }
      if event.type != "transaction" {
        for attachment in hooks.attachments()
        where !hint.attachments.contains(where: { $0.filename == attachment.filename }) {
          hint.attachments.append(attachment)
        }
      }
      return TelemetryPrivacy.scrub(event, installation)
    }
  }

  // Applies the app's breadcrumb processing, then the privacy scrub, as each breadcrumb is added.
  // Feedback carries breadcrumbs as they leave here, since Sentry sends it without beforeSend.
  // Sentry runs beforeBreadcrumbWithHint in place of beforeBreadcrumb, so an app's is cleared.
  @diagnose(
    DeprecatedDeclaration,
    as: ignored,
    reason: "sentry-cocoa 9 prefers its deprecated beforeBreadcrumbWithHint when one is set"
  )
  private static func setBeforeBreadcrumb(_ options: Options, hooks: TelemetryHooks) {
    options.beforeBreadcrumbWithHint = nil
    options.beforeBreadcrumb = { breadcrumb in
      guard let breadcrumb = hooks.processBreadcrumb(breadcrumb) else { return nil }
      return TelemetryPrivacy.scrub(breadcrumb)
    }
  }

  // The App Hang tracker's events for hangs the app recovered from. Its fatal report, whose type
  // starts with "Fatal App Hang", and any type Sentry adds later go out.
  private static let recoveredHangTypes: Set<String> = [
    "App Hang Fully Blocked", "App Hang Non Fully Blocked", "App Hanging",
  ]

  private static func isRecoveredHang(_ event: Event) -> Bool {
    (event.exceptions ?? [])
      .contains { exception in
        guard exception.mechanism?.type == "AppHang", let type = exception.type else {
          return false
        }
        return recoveredHangTypes.contains(type)
      }
  }

  // An empty user, rather than none, keeps Sentry from filling in its installation ID; the privacy
  // scrub then sends the event with no user at all.
  private static func user(_ id: String?) -> User {
    guard let id else { return User() }
    return User(userId: id)
  }
}

// The options Sentry started with, which it reads again as it closes.
private final class StartedOptions: Sendable {
  private let options: Mutex<Options>

  init(_ options: sending Options) { self.options = Mutex(options) }

  func closeWithoutWaiting() { options.withLock { $0.shutdownTimeInterval = 0 } }
}
