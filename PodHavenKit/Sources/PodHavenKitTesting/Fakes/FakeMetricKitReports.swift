// Copyright Justin Bishop, 2026

import Foundation
package import MetricKit
package import PodHavenData

package final class FakeMetricKitReports: MetricKitReporting {
  package let metricReports: AsyncStream<MetricReport>
  package let diagnosticReports: AsyncStream<DiagnosticReport>

  private let metricContinuation: AsyncStream<MetricReport>.Continuation
  private let diagnosticContinuation: AsyncStream<DiagnosticReport>.Continuation
  private let metricReaderStopped = AsyncLatch<Void>()
  private let diagnosticReaderStopped = AsyncLatch<Void>()

  package init() {
    (metricReports, metricContinuation) = AsyncStream.makeStream()
    (diagnosticReports, diagnosticContinuation) = AsyncStream.makeStream()
    metricContinuation.onTermination = { [metricReaderStopped] _ in metricReaderStopped.open() }
    diagnosticContinuation.onTermination = { [diagnosticReaderStopped] _ in
      diagnosticReaderStopped.open()
    }
  }

  // MARK: - Test Helpers

  package func deliver(_ report: MetricReport) {
    metricContinuation.yield(report)
  }

  package func deliver(_ report: DiagnosticReport) {
    diagnosticContinuation.yield(report)
  }

  package func waitForReadersToStop() async throws {
    try await metricReaderStopped.wait()
    try await diagnosticReaderStopped.wait()
  }
}
