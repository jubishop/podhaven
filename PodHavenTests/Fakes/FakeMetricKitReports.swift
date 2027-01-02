// Copyright Justin Bishop, 2026

import Foundation
import MetricKit
import PodHavenData

@testable import PodHaven

final class FakeMetricKitReports: MetricKitReporting {
  let metricReports: AsyncStream<MetricReport>
  let diagnosticReports: AsyncStream<DiagnosticReport>

  private let metricContinuation: AsyncStream<MetricReport>.Continuation
  private let diagnosticContinuation: AsyncStream<DiagnosticReport>.Continuation
  private let metricReaderStopped = AsyncLatch<Void>()
  private let diagnosticReaderStopped = AsyncLatch<Void>()

  init() {
    (metricReports, metricContinuation) = AsyncStream.makeStream()
    (diagnosticReports, diagnosticContinuation) = AsyncStream.makeStream()
    metricContinuation.onTermination = { [metricReaderStopped] _ in metricReaderStopped.open() }
    diagnosticContinuation.onTermination = { [diagnosticReaderStopped] _ in
      diagnosticReaderStopped.open()
    }
  }

  // MARK: - Test Helpers

  func deliver(_ report: MetricReport) {
    metricContinuation.yield(report)
  }

  func deliver(_ report: DiagnosticReport) {
    diagnosticContinuation.yield(report)
  }

  func waitForReadersToStop() async throws {
    try await metricReaderStopped.wait()
    try await diagnosticReaderStopped.wait()
  }
}
