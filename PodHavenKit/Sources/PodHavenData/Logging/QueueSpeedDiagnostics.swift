// Copyright Justin Bishop, 2026

public import FactoryKit
import Foundation
import Logging
public import PodHavenKit
public import SwiftUI

extension Container {
  public var queueSpeedDiagnostics: Factory<QueueSpeedDiagnostics> {
    Factory(self) { QueueSpeedDiagnostics() }.scope(.cached)
  }
}

// Compares how fast the transcription and embedding queues work while the app is in the
// foreground and in the background.
public struct QueueSpeedDiagnostics: Sendable {
  public enum Queue: String, Sendable {
    case transcription
    case embeddings

    fileprivate var workUnit: String {
      switch self {
      case .transcription: "audioSeconds"
      case .embeddings: "episodes"
      }
    }
  }

  public enum AppState: String, CaseIterable, Sendable {
    case foreground
    case background
    case backgroundPlaying
  }

  // Two marks are equal only when the app's state never changed between them.
  public struct StateMark: Equatable, Sendable {
    public let appState: AppState
    fileprivate let stateChanges: Int
  }

  private enum Scene: Sendable {
    case foreground
    case background
  }

  private struct Totals: Sendable {
    var work = 0.0
    var items = 0
    var duration: Duration = .zero
    var slowestItem: Duration = .zero
    var unfinishedItems = 0
    var unfinishedDuration: Duration = .zero
  }

  private struct Storage: Sendable {
    private(set) var scene = Scene.background
    private(set) var playing = false
    private(set) var stateChanges = 0
    var totals: [Queue: [AppState: Totals]] = [:]
    var windowStartedAt: ContinuousClock.Instant?
    var windowWarnings = 0

    var appState: AppState {
      switch scene {
      case .foreground: .foreground
      case .background: playing ? .backgroundPlaying : .background
      }
    }

    var mark: StateMark { StateMark(appState: appState, stateChanges: stateChanges) }

    mutating func move(to scene: Scene, playing: Bool) {
      let previousState = appState
      self.scene = scene
      self.playing = playing
      if appState != previousState { stateChanges += 1 }
    }
  }

  @DynamicInjected(\.continuousClockNow) private var continuousClockNow

  private static let log = Log.as(LogSubsystem.App.queueSpeedDiagnostics)
  private static let warningWindow: Duration = .minutes(15)
  private static let warningLimit = 6

  private let storage = ThreadSafe(Storage())

  fileprivate init() {}

  // MARK: - App State

  public var stateMark: StateMark { storage().mark }

  public func handleScenePhaseChange(to scenePhase: ScenePhase) {
    let scene: Scene
    switch scenePhase {
    case .active: scene = .foreground
    case .background: scene = .background
    default: return
    }
    let changed = storage { storage in
      guard storage.scene != scene else { return false }
      storage.move(to: scene, playing: storage.playing)
      return true
    }
    guard changed else { return }
    logSummary(for: .transcription)
    logSummary(for: .embeddings)
  }

  public func handlePlaybackStatusChange(to status: PlaybackStatus) {
    storage { $0.move(to: $0.scene, playing: status.playing) }
  }

  // MARK: - Measuring

  // Leaves out work during which the app's state changed, since its speed belongs to neither state.
  public func measure<Result>(
    _ queue: Queue,
    work: Double,
    operation: () async throws -> Result
  ) async rethrows -> Result {
    let startedAt = continuousClockNow()
    let mark = stateMark
    do {
      let result = try await operation()
      record(queue, startedAt: startedAt, mark: mark) { totals, duration in
        totals.work += work
        totals.items += 1
        totals.duration += duration
        totals.slowestItem = max(totals.slowestItem, duration)
      }
      return result
    } catch {
      record(queue, startedAt: startedAt, mark: mark) { totals, duration in
        totals.unfinishedItems += 1
        totals.unfinishedDuration += duration
      }
      throw error
    }
  }

  private func record(
    _ queue: Queue,
    startedAt: ContinuousClock.Instant,
    mark: StateMark,
    update: (inout Totals, Duration) -> Void
  ) {
    let duration = continuousClockNow() - startedAt
    storage { storage in
      guard storage.mark == mark else { return }
      update(&storage.totals[queue, default: [:]][mark.appState, default: Totals()], duration)
    }
  }

  // MARK: - Summaries

  // Logs what the queue did since its last summary, as warnings because `SentryLogHandler` forwards
  // nothing lower. `SentryLogHandler.send` can send a routine summary at info.
  public func logSummary(for queue: Queue) {
    let now = continuousClockNow()
    let summaries = storage { storage -> [(state: AppState, totals: Totals, level: Logger.Level)] in
      guard let totals = storage.totals.removeValue(forKey: queue) else { return [] }
      if storage.windowStartedAt == nil
        || now - (storage.windowStartedAt ?? now) >= Self.warningWindow
      {
        storage.windowStartedAt = now
        storage.windowWarnings = 0
      }
      var summaries: [(state: AppState, totals: Totals, level: Logger.Level)] = []
      for state in AppState.allCases {
        guard let stateTotals = totals[state] else { continue }
        let permitted = storage.windowWarnings < Self.warningLimit
        if permitted { storage.windowWarnings += 1 }
        summaries.append((state, stateTotals, permitted ? .warning : .info))
      }
      return summaries
    }
    for (state, totals, level) in summaries {
      Self.log.log(
        level: level,
        """
        event=queueSpeed queue=\(queue.rawValue) appState=\(state.rawValue) \
        \(queue.workUnit)=\(totals.work) wallSeconds=\(totals.duration.asTimeInterval) \
        items=\(totals.items) slowestItemSeconds=\(totals.slowestItem.asTimeInterval) \
        unfinishedItems=\(totals.unfinishedItems) \
        unfinishedSeconds=\(totals.unfinishedDuration.asTimeInterval)
        """
      )
    }
  }
}
