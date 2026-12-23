import Foundation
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

  /// Whether this build reports to Sentry, which only release builds do.
  public let isReporting: Bool
  // The current Sentry environment, which logs carry as an attribute.
  private let environment: Mutex<String>

  private init(isReporting: Bool, environment: String) {
    self.isReporting = isReporting
    self.environment = Mutex(environment)
  }

  /// Starts Sentry for a release build, and leaves it stopped for a development one. Call it once,
  /// early in launch, before anything captures.
  public static func start(
    _ configuration: TelemetryConfiguration,
    hooks: TelemetryHooks = TelemetryHooks()
  ) -> Telemetry {
    guard case .release(let environment) = configuration.environment else {
      return Telemetry(isReporting: false, environment: "development")
    }
    let telemetry = Telemetry(isReporting: true, environment: environment)
    let options = telemetry.options(configuration, environment, hooks)
    if !options.enableAutoSessionTracking {
      Installation(cacheDirectoryPath: options.cacheDirectoryPath).deleteSessions()
    }
    SentrySDK.start(options: options)
    // Started on another thread, Sentry fills in the scope later, on the main one.
    if Thread.isMainThread {
      removeDeviceHash()
    } else {
      DispatchQueue.main.async { removeDeviceHash() }
    }
    return telemetry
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
    SentrySDK.setUser(Self.user(id))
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

  private func options(
    _ configuration: TelemetryConfiguration,
    _ environment: String,
    _ hooks: TelemetryHooks
  ) -> Options {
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
    Self.setBeforeSend(options, configuration, installation, hooks: hooks)
    Self.setBeforeBreadcrumb(options, hooks: hooks)
    options.beforeSendSpan = TelemetryPrivacy.scrub
    options.beforeSendLog = { log in
      let environment = self.environment.withLock { $0 }
      log.setAttribute(SentryLog.Attribute(string: environment), forKey: "sentry.environment")
      return TelemetryPrivacy.scrub(log, installation)
    }
    let processMetric = options.beforeSendMetric ?? { $0 }
    options.beforeSendMetric = { metric in
      processMetric(metric).map { TelemetryPrivacy.scrub($0, installation) }
    }
    return options
  }

  // Applies the hang and crash text policies, then the app's processing and attachments, then the
  // privacy scrub. Attachments go through the hint because Sentry doesn't send a scope's attachments
  // with an event from an earlier process, such as a crash report sent on the next launch. Sentry 9
  // passes transactions through here too, and they hold only timings, so they go without the app's
  // files.
  @diagnose(
    DeprecatedDeclaration,
    as: ignored,
    reason:
      "sentry-cocoa 9 attaches files to every event only through beforeSendWithHint; 10 adds the hint to beforeSend"
  )
  private static func setBeforeSend(
    _ options: Options,
    _ configuration: TelemetryConfiguration,
    _ installation: Installation,
    hooks: TelemetryHooks
  ) {
    options.beforeSendWithHint = { event, hint in
      if configuration.hangReporting == .fatalOnly, isRecoveredHang(event) { return nil }
      if configuration.crashText == .drop { TelemetryPrivacy.dropCrashText(from: event, hint) }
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
