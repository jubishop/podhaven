// Copyright Justin Bishop, 2026

import Foundation
import Logging
import MetricKit

// One metric report's exit counts for one scope.
struct MetricKitExitSummary {
  let scope: String
  // Names of the exit reasons that signal an app defect and have a nonzero
  // count in this report, in a stable order. A graceful exit and an iOS
  // memory-pressure jettison of a suspended app are both routine reclaim, so
  // neither contributes. Drives the escalation, the message, and the Sentry
  // fingerprint, so recurrences of one failure mode share one Sentry issue
  // whatever their counts.
  let abnormalReasons: [String]
  let metadata: Logging.Logger.Metadata

  init(_ metric: ForegroundTerminationMetric, from report: MetricReport) {
    self.init(
      scope: "foreground",
      routine: [("normalAppExit", metric.normalTerminationCount)],
      abnormal: [
        ("memoryResourceLimit", metric.memoryLimitTerminationCount),
        ("badAccess", metric.badAccessTerminationCount),
        ("abnormal", metric.abnormalTerminationCount),
        ("illegalInstruction", metric.illegalInstructionTerminationCount),
        ("appWatchdog", metric.watchdogTerminationCount),
      ],
      report: report
    )
  }

  init(_ metric: BackgroundTerminationMetric, from report: MetricReport) {
    self.init(
      scope: "background",
      routine: [
        ("normalAppExit", metric.normalTerminationCount),
        ("memoryPressure", metric.systemPressureTerminationCount),
      ],
      abnormal: [
        ("memoryResourceLimit", metric.memoryLimitTerminationCount),
        ("cpuResourceLimit", metric.highCPUTerminationCount),
        ("badAccess", metric.badAccessTerminationCount),
        ("abnormal", metric.abnormalTerminationCount),
        ("illegalInstruction", metric.illegalInstructionTerminationCount),
        ("appWatchdog", metric.watchdogTerminationCount),
        ("suspendedWithLockedFile", metric.fileLockTerminationCount),
        ("backgroundTaskAssertionTimeout", metric.taskTimeoutTerminationCount),
      ],
      report: report
    )
  }

  private init(
    scope: String,
    routine: [(String, Int)],
    abnormal: [(String, Int)],
    report: MetricReport
  ) {
    self.scope = scope
    abnormalReasons = abnormal.filter { $0.1 > 0 }.map(\.0)

    var version = "unknown"
    var build = "unknown"
    var multipleVersions = "unknown"
    if let environment = report.environment {
      if !environment.latestApplicationVersion.isEmpty {
        version = String(environment.latestApplicationVersion.prefix(64))
      }
      if !environment.applicationBuildVersion.isEmpty {
        build = String(environment.applicationBuildVersion.prefix(64))
      }
      multipleVersions = String(environment.includesMultipleApplicationVersions)
    }
    var metadata: Logging.Logger.Metadata = [
      "metricKit.kind": "aggregate_exits",
      "metricKit.scope": .string(scope),
      "metricKit.periodStart": .string(report.timeRange.start.ISO8601Format()),
      "metricKit.periodEnd": .string(report.timeRange.end.ISO8601Format()),
      "metricKit.latestVersion": .string(version),
      "metricKit.payloadBuild": .string(build),
      "metricKit.multipleVersions": .string(multipleVersions),
      "metricKit.attribution": "reporting_period",
    ]
    for (reason, count) in routine + abnormal { metadata[reason] = .string(String(count)) }
    self.metadata = metadata
  }

  var level: Logging.Logger.Level { abnormalReasons.isEmpty ? .info : .error }

  // Per-reason counts ride in metadata, so the message names only the reasons.
  var message: String {
    abnormalReasons.isEmpty
      ? "MetricKit \(scope)-exit metrics — routine"
      : "MetricKit \(scope)-exit metrics — abnormal: \(abnormalReasons.joined(separator: ", "))"
  }
}
