// Copyright Justin Bishop, 2026

public import FactoryKit
import Foundation
import Logging
import PodHavenKit
import os

extension Container {
  public var podcastDetailPerformanceDiagnostics: Factory<PodcastDetailPerformanceDiagnostics> {
    Factory(self) { PodcastDetailPerformanceDiagnostics() }.scope(.cached)
  }
}

public struct PodcastDetailPerformanceDiagnostics: Sendable {
  public enum Phase: String, Sendable {
    case stateComparison
    case stateTransition
    case episodeProjection
    case filterRefresh

    fileprivate var warningThreshold: Duration {
      switch self {
      case .stateComparison: .milliseconds(100)
      case .stateTransition, .episodeProjection, .filterRefresh: .milliseconds(250)
      }
    }
  }

  private struct Sample: Sendable {
    let sequence: Int
    let date: Date
    let phase: Phase
    let duration: Duration
    let episodeCount: Int
    let mainThread: Bool
    let thermalPressure: ThermalPressure
    let scenePhase: String
  }

  private struct Storage: Sendable {
    var nextSequence = 1
    var samples: [Sample] = []
  }

  @DynamicInjected(\.continuousClockNow) private var continuousClockNow
  @DynamicInjected(\.dateProvider) private var dateProvider
  @DynamicInjected(\.problemReports) private var problemReports
  @DynamicInjected(\.sharedState) private var sharedState

  private static let log = Log.as(LogSubsystem.PodcastsView.detail)
  private static let sampleCapacity = 32
  private static let signposter = OSSignposter(
    subsystem: AppInfo.bundleIdentifier,
    category: "PodcastDetailPerformance"
  )

  private let storage = ThreadSafe(Storage())

  fileprivate init() {}

  @concurrent package func statesEqual(
    _ lhs: PodcastDetailState,
    _ rhs: PodcastDetailState
  ) async -> Bool {
    measure(.stateComparison, episodeCount: max(lhs.episodeCount, rhs.episodeCount)) { lhs == rhs }
  }

  @discardableResult
  public func measure<Result>(
    _ phase: Phase,
    episodeCount: Int,
    file: String = #fileID,
    function: String = #function,
    line: UInt = #line,
    operation: () throws -> Result
  ) rethrows -> Result {
    let timeline = Log.Operation(
      Self.log,
      kind: "detail.\(phase.rawValue)",
      count: episodeCount,
      file: file,
      function: function,
      line: line
    )
    let startedAt = continuousClockNow()
    let signpostName: StaticString =
      switch phase {
      case .stateComparison: "StateComparison"
      case .stateTransition: "StateTransition"
      case .episodeProjection: "EpisodeProjection"
      case .filterRefresh: "FilterRefresh"
      }
    let signpostState = Self.signposter.beginInterval(signpostName)
    defer {
      Self.signposter.endInterval(signpostName, signpostState)
      record(
        phase: phase,
        startedAt: startedAt,
        episodeCount: episodeCount,
        mainThread: Thread.isMainThread
      )
      timeline.record(.completed)
    }
    return try operation()
  }

  // Leaves out the samples from before someone last turned problem reports on.
  package func sentryContext() -> [String: Any] {
    let choice = problemReports.choice
    let samples = storage().samples.filter { choice.covers($0.date) }
    return [
      "capacity": Self.sampleCapacity,
      "samples": samples.map { sample in
        [
          "sequence": sample.sequence,
          "phase": sample.phase.rawValue,
          "durationMs": sample.duration.asTimeInterval * 1_000,
          "episodeCount": sample.episodeCount,
          "mainThread": sample.mainThread,
          "thermalPressure": sample.thermalPressure.rawValue,
          "scenePhase": sample.scenePhase,
        ] as [String: Any]
      },
    ]
  }

  private func record(
    phase: Phase,
    startedAt: ContinuousClock.Instant,
    episodeCount: Int,
    mainThread: Bool
  ) {
    let duration = continuousClockNow() - startedAt
    let date = dateProvider.now
    let thermalPressure = sharedState.thermalPressure
    let scenePhase = String(describing: sharedState.scenePhase)
    let sample = storage { storage in
      let sample = Sample(
        sequence: storage.nextSequence,
        date: date,
        phase: phase,
        duration: duration,
        episodeCount: episodeCount,
        mainThread: mainThread,
        thermalPressure: thermalPressure,
        scenePhase: scenePhase
      )
      storage.nextSequence += 1
      storage.samples.append(sample)
      if storage.samples.count > Self.sampleCapacity {
        storage.samples.removeFirst(storage.samples.count - Self.sampleCapacity)
      }
      return sample
    }
    guard duration >= phase.warningThreshold else { return }
    Self.log.warning(
      "podcastDetailPerf phase=\(phase.rawValue) durationMs=\(duration.asTimeInterval * 1_000) episodeCount=\(episodeCount) mainThread=\(mainThread) sequence=\(sample.sequence) thermalPressure=\(thermalPressure.rawValue) scenePhase=\(scenePhase)"
    )
  }
}
