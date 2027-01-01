// Copyright Justin Bishop, 2026

import Foundation
public import Logging
import PodHavenKit

// Process-wide swift-log bootstrap with per-test capture sinks. `LoggingSystem.bootstrap`
// is one-shot per process; Swift Testing runs cases concurrently, so capture installs
// once and routes events into whichever test's `@TaskLocal` sink is active.
//
// `withSink` supports swift-log assertions without re-bootstrapping per case.
public enum LogCapture {
  public struct Captured: Sendable {
    public let label: String
    public let level: Logging.Logger.Level
    public let message: String
    public let source: String
    public let file: String
    public let function: String
    public let line: UInt
    public let metadata: [String: String]
    public let taskBasePriority: TaskPriority?
  }

  public final class Sink: Sendable {
    private let storage = ThreadSafe<[Captured]>([])
    private let onCapture: @Sendable (Captured) -> Void

    public init(onCapture: @escaping @Sendable (Captured) -> Void = { _ in }) {
      self.onCapture = onCapture
    }

    public func append(_ captured: Captured) {
      storage { $0.append(captured) }
      onCapture(captured)
    }

    public func captured() -> [Captured] {
      storage()
    }
  }

  @TaskLocal fileprivate static var current: Sink?

  private static let installed = ThreadSafe(false)

  public static func installOnce() {
    let alreadyInstalled = installed { wasInstalled in
      let was = wasInstalled
      wasInstalled = true
      return was
    }
    guard !alreadyInstalled else { return }
    LoggingSystem.bootstrap { label in
      MultiplexLogHandler([
        StreamLogHandler.standardError(label: label),
        CapturingLogHandler(label: label),
      ])
    }
  }

  public static func withSink<T>(_ operation: (Sink) throws -> T) rethrows -> T {
    let sink = Sink()
    return try $current.withValue(sink) { try operation(sink) }
  }

  public static func withSink<T>(
    onCapture: @escaping @Sendable (Captured) -> Void = { _ in },
    _ operation: (Sink) async throws -> T
  ) async rethrows -> T {
    let sink = Sink(onCapture: onCapture)
    return try await $current.withValue(sink) { try await operation(sink) }
  }
}

private struct CapturingLogHandler: LogHandler {
  var metadata: Logging.Logger.Metadata = [:]
  var metadataProvider: Logging.Logger.MetadataProvider?
  var logLevel: Logging.Logger.Level = .trace

  let label: String

  subscript(metadataKey metadataKey: String) -> Logging.Logger.Metadata.Value? {
    get { metadata[metadataKey] }
    set { metadata[metadataKey] = newValue }
  }

  func log(event: LogEvent) {
    guard let sink = LogCapture.current else { return }
    sink.append(
      LogCapture.Captured(
        label: label,
        level: event.level,
        message: event.message.description,
        source: event.source,
        file: event.file,
        function: event.function,
        line: event.line,
        metadata:
          LogKit.merge(handler: metadata, provider: metadataProvider, oneOff: event.metadata)
          .mapValues { $0.description },
        taskBasePriority: Task.basePriority
      )
    )
  }
}
