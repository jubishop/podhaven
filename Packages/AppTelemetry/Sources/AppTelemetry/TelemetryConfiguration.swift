import Sentry

/// Where a build runs. Only release builds start Sentry.
public enum TelemetryEnvironment: Sendable, Equatable {
  /// Debug builds, the Simulator, and tests: Sentry never starts, so nothing is sent.
  case development
  /// A build that people run, with its Sentry environment, such as "production" or "testflight".
  case release(String)
}

/// Which of Sentry's App Hang tracker events go out.
public enum HangReporting: Sendable, Equatable {
  /// Only the tracker's fatal report, sent on the next launch when iOS or the person ended the app
  /// during a hang. MetricKit's hang diagnostics, which iOS itself records, report the rest.
  case fatalOnly
  /// Every tracker event, including one for each hang the app recovered from.
  case all
}

/// Whether a crash goes to Sentry with its text, which can hold what people typed: an exception's
/// reason can describe what is on screen, and a register can hold a string itself.
public enum CrashText: Sendable, Equatable {
  /// A crash keeps its type, signal, and stacks, and goes without its text, the registers and memory
  /// address that can hold text, and iOS's raw diagnostic of it. An address in a stack, a hang's
  /// included, goes as zero when no loaded code is there. An app whose reports must hold no content
  /// needs this.
  case drop
  /// A crash goes with everything Sentry and iOS gather, such as "Index out of range".
  case keep
}

/// What identifies a build to Sentry and where it runs.
public struct TelemetryConfiguration: Sendable {
  /// The app's Sentry project DSN. It is public: every release build contains it.
  public var dsn: String
  public var bundleID: String
  /// The marketing version, CFBundleShortVersionString.
  public var version: String
  /// The build number, CFBundleVersion.
  public var build: String
  /// The commit the build came from, sent as the git-commit-hash tag.
  public var gitCommit: String
  public var environment: TelemetryEnvironment
  /// It has no default, so no app sends crash text without having chosen to.
  public var crashText: CrashText
  /// An opaque ID for the person or install, or nil for none until the app sets one.
  public var userID: String?
  public var hangReporting: HangReporting
  /// What someone chose about the app's reports, or nil for an app that doesn't let them choose, whose
  /// reports always go. An app that does passes it at each launch, so that `setReportChoice` can change
  /// it.
  public var reportChoice: ReportChoice?

  public init(
    dsn: String,
    bundleID: String,
    version: String,
    build: String,
    gitCommit: String,
    environment: TelemetryEnvironment,
    crashText: CrashText,
    userID: String? = nil,
    hangReporting: HangReporting = .fatalOnly,
    reportChoice: ReportChoice? = nil
  ) {
    self.dsn = dsn
    self.bundleID = bundleID
    self.version = version
    self.build = build
    self.gitCommit = gitCommit
    self.environment = environment
    self.crashText = crashText
    self.userID = userID
    self.hangReporting = hangReporting
    self.reportChoice = reportChoice
  }

  /// Sentry's release name for the build, in the form Sentry gives it by default.
  public var release: String { "\(bundleID)@\(version)+\(build)" }
}

/// The app's own additions to what Telemetry sends.
public struct TelemetryHooks: Sendable {
  /// Attachments for every event but a transaction, such as recent log files. Telemetry asks for
  /// them as each event goes out, crash reports sent on the next launch included, and adds each one
  /// whose file name the event lacks. A path attachment is read as it is sent. Feedback takes only
  /// the attachments `sendFeedback` gets. Telemetry can't date what is inside one, so once someone
  /// turns reports on again, the app leaves out what it logged before `ReportChoice.on(since:)`.
  public var attachments: @Sendable () -> [Attachment]
  /// Changes or drops an event, as Sentry's beforeSend does: return nil to drop it. It runs after
  /// the hang policy and `CrashText.drop`, so it never sees text a crash goes without, and before
  /// the privacy scrub, so the scrub sees what it adds. An event that Sentry found no user for, such
  /// as MetricKit's report of an earlier run, has none here, so this can set one.
  public var processEvent: @Sendable (Event) -> Event?
  /// Changes or drops each breadcrumb as it is added, as Sentry's beforeBreadcrumb does: return nil
  /// to drop it. It runs before the privacy scrub, and events and feedback carry what it returns, so
  /// it is where an app scrubs its content from breadcrumbs: feedback skips `processEvent`.
  /// Breadcrumbs added straight to a scope skip it, as they skip beforeBreadcrumb.
  public var processBreadcrumb: @Sendable (Breadcrumb) -> Breadcrumb?
  /// Sets other Sentry options, such as tracing, or sessions and the tracing of files and Core Data,
  /// which Telemetry leaves off. It applies its privacy settings and callbacks afterward, so this
  /// can't turn them off, and runs an `initialScope` set here after its own, which sets the commit
  /// tag and user. `setReportChoice` runs both again.
  public var configureOptions: @Sendable (Options) -> Void

  public init(
    attachments: @escaping @Sendable () -> [Attachment] = { [] },
    processEvent: @escaping @Sendable (Event) -> Event? = { $0 },
    processBreadcrumb: @escaping @Sendable (Breadcrumb) -> Breadcrumb? = { $0 },
    configureOptions: @escaping @Sendable (Options) -> Void = { _ in }
  ) {
    self.attachments = attachments
    self.processEvent = processEvent
    self.processBreadcrumb = processBreadcrumb
    self.configureOptions = configureOptions
  }
}
