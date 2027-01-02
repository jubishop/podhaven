// Copyright Justin Bishop, 2026

public import FactoryKit
import Foundation
import Logging
public import MetricKit
import PodHavenKit
package import Sentry

extension Container {
  package var metricKitReports: Factory<any MetricKitReporting> {
    Factory(self) { MetricManager() }.scope(.cached)
  }

  public var metricKitMonitor: Factory<MetricKitMonitor> {
    Factory(self) { MetricKitMonitor() }.scope(.cached)
  }

  package var metricKitExitCapture: Factory<@Sendable (Sentry.Event) -> Void> {
    Factory(self) { { event in SentrySDK.capture(event: event) } }
  }
}

// Every MetricManager receives every report, but loops over one manager's sequence split its
// reports between them, so only MetricKitMonitor reads this one.
package protocol MetricKitReporting: Sendable {
  associatedtype MetricReports: AsyncSequence<MetricReport, Never>
  associatedtype DiagnosticReports: AsyncSequence<DiagnosticReport, Never>

  var metricReports: MetricReports { get }
  var diagnosticReports: DiagnosticReports { get }
}

extension MetricManager: MetricKitReporting {}

public final class MetricKitMonitor: Sendable {
  private struct CaptureCount: Sendable {
    let timeRange: DateInterval
    var eligible = 0
  }

  private static let log = Log.as(LogSubsystem.App.metricKit)

  private let tasks = ThreadSafe<[Task<Void, Never>]>([])
  private let captureCount = ThreadSafe<CaptureCount?>(nil)

  fileprivate init() {}

  deinit {
    for task in tasks() { task.cancel() }
  }

  public func start() {
    let reports = Container.shared.metricKitReports()
    let longLivedTasks = Container.shared.longLivedTasks()
    let priority = Container.shared.taskPriority()(.utility)
    let started = tasks { tasks in
      guard tasks.isEmpty else { return false }
      tasks = [
        longLivedTasks.run(priority: priority) { [weak self] in
          for await report in reports.metricReports {
            guard !Task.isCancelled, let self else { return }
            receive(report)
          }
        },
        longLivedTasks.run(priority: priority) { [weak self] in
          for await report in reports.diagnosticReports {
            guard !Task.isCancelled, let self else { return }
            receive(report)
          }
        },
      ]
      return true
    }
    if started { Self.log.debug("Started reading MetricKit reports") }
  }

  // MARK: - Reports

  // A report can describe an earlier process, so its time range and environment must remain
  // separate from the launch that receives it.

  public func receive(_ report: MetricReport) {
    // fullDayEntry traps without an entry.
    guard isReportable(from: report.timeRange.start), !report.intervalEntries.isEmpty
    else { return }
    for result in report.intervalEntries.fullDayEntry.values {
      switch result {
      case .foregroundTermination(let metric):
        emit(MetricKitExitSummary(metric, from: report), for: report.timeRange)
      case .backgroundTermination(let metric):
        emit(MetricKitExitSummary(metric, from: report), for: report.timeRange)
      default:
        break
      }
    }
  }

  // Sentry's native MetricKit integration files hang, CPU, and disk-write issues, but skips crashes
  // and memory exceptions, so this forwards those itself.
  public func receive(_ report: DiagnosticReport) {
    guard isReportable(from: report.timeRange.start) else { return }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let json: Data
    do {
      json = try encoder.encode(report)
    } catch {
      Self.log.caughtError("Could not encode a MetricKit diagnostic report", error)
      return
    }

    switch report.result {
    case .crash(let crash):
      record(json, as: "crash")
      guard let termination = MetricKitCrashTermination(crash) else {
        Self.log.debug(
          """
          MetricKit crash diagnostic left to the in-process crash reporter: \
          signal=\(crash.signal?.description ?? "none"), \
          exceptionType=\(crash.exceptionType?.description ?? "none")
          """
        )
        return
      }
      forward(report, json: json, termination: termination, tree: crash.callStackTree, crash: crash)
    case .memoryException(let diagnostic):
      record(json, as: "memoryException")
      forward(report, json: json, termination: .memoryLimit, tree: diagnostic.callStackTree)
    case .hang:
      record(json, as: "hang")
    case .cpuException:
      record(json, as: "cpuException")
    case .diskWriteException:
      record(json, as: "diskWriteException")
    case .appLaunch:
      record(json, as: "appLaunch")
    @unknown default:
      record(json, as: "unknown")
    }
  }

  // The log record and the event would both date from the report's arrival, so nothing later would
  // leave out one that covers a time when reports were off.
  private func isReportable(from begin: Date) -> Bool {
    guard !Container.shared.problemReports().choice.covers(begin) else { return true }
    Self.log.debug("Skipped a MetricKit payload from a time when problem reports were off")
    return false
  }

  // The report rides verbatim in metadata so the call-stack tree (binary UUID and offset per frame)
  // stays machine-parseable for offline symbolication; .notice keeps the entry out of Sentry Logs.
  private func record(_ json: Data, as category: String) {
    Self.log.notice(
      "MetricKit \(category) diagnostic received",
      metadata: ["metricKitDiagnostic": .string(String(decoding: json, as: UTF8.self))]
    )
  }

  // MARK: - Forwarding

  private func forward(
    _ report: DiagnosticReport,
    json: Data,
    termination: MetricKitCrashTermination,
    tree: CallStackTree,
    crash: CrashDiagnostic? = nil
  ) {
    // Diagnostics delivered together share one time range.
    let eligible = captureCount { captureCount in
      var count = CaptureCount(timeRange: report.timeRange)
      if let captureCount, captureCount.timeRange == report.timeRange { count = captureCount }
      count.eligible += 1
      captureCount = count
      return count.eligible
    }
    guard eligible <= MetricKitCrashReport.maximumCapturesPerPeriod else {
      Self.log.warning(
        """
        Skipped a MetricKit \(termination.rawValue) crash diagnostic beyond the capture limit \
        for its reporting period: eligible=\(eligible)
        """
      )
      return
    }

    let launchTimeline = Container.shared.launchTimeline()
      .crashContext(pid: report.environment.processID, endingBy: report.timeRange.end)
    let crashReport: MetricKitCrashReport
    do {
      crashReport = try MetricKitCrashReport(
        report,
        json: json,
        termination: termination,
        tree: tree,
        crash: crash,
        launchTimeline: launchTimeline
      )
    } catch {
      Self.log.caughtError(
        "Could not convert a MetricKit \(termination.rawValue) crash diagnostic for Sentry",
        error
      )
      return
    }
    Container.shared.metricKitCrashCapture()(crashReport.event, crashReport.attachments)
    Self.log.info(
      """
      Forwarded MetricKit \(termination.rawValue) crash diagnostic to Sentry: \
      frames=\(crashReport.frameCount), attachment=\(crashReport.attachmentStatus), \
      launchTimeline=\(launchTimeline["attribution"] ?? "missing")
      """
    )
  }

  // Sentry groups by in-app stack before message, and every exit summary shares
  // this call site. Abnormal summaries therefore log below CrashReportHandler's
  // threshold and send their own event, fingerprinted by scope and reasons.
  private func emit(_ summary: MetricKitExitSummary, for period: DateInterval) {
    Self.log.log(level: summary.level, "\(summary.message)", metadata: summary.metadata)
    guard !summary.abnormalReasons.isEmpty else { return }

    let event = Sentry.Event(level: .error)
    event.message = SentryMessage(formatted: summary.message)
    event.fingerprint = ["metrickit-exit", summary.scope] + summary.abnormalReasons
    event.tags = ["metrickit-exit": summary.scope]
    var context: [String: [String: Any]] = [
      "metrickit_exit": summary.metadata.mapValues(\.description)
    ]
    // An assertion-timeout count names no launch or assertion, so the launches' own records
    // of their background executions stand in.
    if summary.abnormalReasons.contains("backgroundTaskAssertionTimeout") {
      let executions = Container.shared.launchTimeline()
        .backgroundExecutionContext(from: period.start, to: period.end)
      context["background_executions"] = executions
      Self.log.info(
        """
        Attached background executions to the \(summary.scope) exit summary: \
        coverage=\(executions["coverage"] ?? "missing"), \
        launches=\(executions["launchesWithExecutions"] ?? 0)
        """
      )
    }
    event.context = context
    Container.shared.metricKitExitCapture()(event)
  }
}
