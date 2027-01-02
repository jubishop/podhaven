// Copyright Justin Bishop, 2026

public import Foundation
import Logging
import Synchronization

public final class SiriResolutionOperation: Sendable {
  public enum Phase: String, Codable, Sendable { case queued, read, decode, match, finished }

  public struct Summary: Codable, Sendable {
    public let operationID: UUID
    public let startedAt: Date
    public let mode: String
    public let requestMode: String
    public let mediaType: Int
    public let callbackMainThread: Bool
    public var unsupportedOptions: [String]?
    public var workerMainThread = false
    public var phase = Phase.queued
    public var readMs = 0.0
    public var decodeMs = 0.0
    public var matchMs = 0.0
    public var totalMs = 0.0
    public var bytes = 0
    public var entries = 0
    public var maxTitleBytes = 0
    public var matches: Int?
    public var outcome = "pending"

    public init(
      operationID: UUID,
      startedAt: Date,
      mode: String,
      requestMode: String,
      mediaType: Int,
      callbackMainThread: Bool,
      unsupportedOptions: [String]? = nil
    ) {
      self.operationID = operationID
      self.startedAt = startedAt
      self.mode = mode
      self.requestMode = requestMode
      self.mediaType = mediaType
      self.callbackMainThread = callbackMainThread
      self.unsupportedOptions = unsupportedOptions
    }
  }

  @TaskLocal public static var current: SiriResolutionOperation?
  public let id = UUID()
  private let state: Mutex<Summary>
  private let started = ProcessInfo.processInfo.systemUptime
  private let phaseStarted = Mutex(ProcessInfo.processInfo.systemUptime)
  private let report: @Sendable (Summary) -> Void
  private static let log = Log.as(LogSubsystem.Siri.resolution)

  package init(
    mode: String,
    requestMode: String,
    mediaType: Int,
    unsupportedOptions: [String],
    report: @escaping @Sendable (Summary) -> Void
  ) {
    state = Mutex(
      Summary(
        operationID: id,
        startedAt: Date(),
        mode: mode,
        requestMode: requestMode,
        mediaType: mediaType,
        callbackMainThread: Thread.isMainThread,
        unsupportedOptions: unsupportedOptions
      )
    )
    self.report = report
  }

  public func begin(_ phase: Phase) {
    let now = ProcessInfo.processInfo.systemUptime
    let elapsed = phaseStarted.withLock { (now - $0) * 1_000 }
    let summary = state.withLock { summary in
      switch summary.phase {
      case .read: summary.readMs += elapsed
      case .decode: summary.decodeMs += elapsed
      case .match: summary.matchMs += elapsed
      case .queued, .finished: break
      }
      summary.totalMs = (now - started) * 1_000
      summary.workerMainThread = summary.workerMainThread || Thread.isMainThread
      summary.phase = phase
      return summary
    }
    report(summary)
    phaseStarted.withLock { $0 = ProcessInfo.processInfo.systemUptime }
  }

  func readBytes(_ count: Int) { state.withLock { $0.bytes = count } }

  public func decoded(_ catalog: SiriCatalog) {
    state.withLock { summary in
      summary.entries = catalog.podcasts.reduce(0) { $0 + 1 + $1.episodes.count }
      summary.maxTitleBytes = catalog.podcasts.reduce(0) { longest, podcast in
        podcast.episodes.reduce(max(longest, podcast.title.utf8.count)) {
          max($0, $1.title.utf8.count)
        }
      }
    }
  }

  public func finish(outcome: String, matches: Int? = nil) {
    state.withLock {
      $0.outcome = outcome
      $0.matches = matches
    }
    begin(.finished)
    let summary = state.withLock { $0 }
    Self.log.debug(
      "Siri catalog operation completed",
      metadata: [
        "operationID": .string(summary.operationID.uuidString),
        "mode": .string(summary.mode), "requestMode": .string(summary.requestMode),
        "mediaType": .stringConvertible(summary.mediaType),
        "readMs": .stringConvertible(summary.readMs),
        "decodeMs": .stringConvertible(summary.decodeMs),
        "matchMs": .stringConvertible(summary.matchMs),
        "totalMs": .stringConvertible(summary.totalMs),
        "bytes": .stringConvertible(summary.bytes), "entries": .stringConvertible(summary.entries),
        "maxTitleBytes": .stringConvertible(summary.maxTitleBytes),
        "callbackMainThread": .stringConvertible(summary.callbackMainThread),
        "workerMainThread": .stringConvertible(summary.workerMainThread),
        "unsupportedOptions": .stringConvertible(summary.unsupportedOptions ?? []),
        "outcome": .string(summary.outcome),
      ]
    )
  }
}
