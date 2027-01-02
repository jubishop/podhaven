// Copyright Justin Bishop, 2026

public import FactoryKit
import Foundation
import Logging
import PodHavenKit
import os

extension Container {
  public var processActivationDiagnostics: Factory<ProcessActivationDiagnostics> {
    Factory(self) { ProcessActivationDiagnostics() }.scope(.cached)
  }
}

public struct ProcessActivationDiagnostics: Sendable {
  public enum Milestone: String, CaseIterable, Sendable {
    case launched
    case activated
    case contentInserted
    case contentAppeared
  }

  private struct Mark: Sendable {
    let date: Date
    let uptime: TimeInterval
    let mainThread: Bool
    let availableMemoryBytes: Int
    let thermalPressure: ThermalPressure
  }

  private struct Storage: Sendable {
    var launchApplicationState: String?
    var prewarmed: Bool?
    var marks: [Milestone: Mark] = [:]
  }

  @DynamicInjected(\.dateProvider) private var dateProvider
  @DynamicInjected(\.problemReports) private var problemReports
  @DynamicInjected(\.sharedState) private var sharedState

  private static let log = Log.as(LogSubsystem.App.processActivationDiagnostics)

  private let storage = ThreadSafe(Storage())

  fileprivate init() {}

  // Takes the state's name, as `applicationStateName` gives it.
  public func recordLaunch(applicationState state: String, prewarmed: Bool) {
    let recorded = storage { storage in
      guard storage.launchApplicationState == nil else { return false }
      storage.launchApplicationState = state
      storage.prewarmed = prewarmed
      return true
    }
    guard recorded else { return }
    Self.log.debug("Process launch state: \(state), prewarmed: \(prewarmed)")
    record(.launched)
  }

  public func record(_ milestone: Milestone) {
    let mark = Mark(
      date: dateProvider.now,
      uptime: ProcessInfo.processInfo.systemUptime,
      mainThread: Thread.isMainThread,
      availableMemoryBytes: Self.availableMemoryBytes,
      thermalPressure: sharedState.thermalPressure
    )
    let recorded = storage { storage in
      guard storage.marks[milestone] == nil else { return false }
      storage.marks[milestone] = mark
      return true
    }
    guard recorded else { return }
    Self.log.debug(
      "Process activation milestone: \(milestone.rawValue)",
      metadata: [
        "activationMilestone": .string(milestone.rawValue),
        "uptime": .stringConvertible(mark.uptime),
        "mainThread": .stringConvertible(mark.mainThread),
        "availableMemoryBytes": .stringConvertible(mark.availableMemoryBytes),
        "thermalPressure": .string(mark.thermalPressure.rawValue),
      ]
    )
  }

  private static var availableMemoryBytes: Int {
    #if os(iOS)
    os_proc_available_memory()
    #else
    // What iOS gives for a process with no limit, as macOS sets none.
    0
    #endif
  }

  package func sentryContext() -> [String: Any] {
    let choice = problemReports.choice
    let storage = storage()
    let captureUptime = ProcessInfo.processInfo.systemUptime
    var context: [String: Any] = [
      "captureUptime": captureUptime,
      "milestones": Milestone.allCases.compactMap { milestone -> [String: Any]? in
        guard let mark = storage.marks[milestone], choice.covers(mark.date) else { return nil }
        return [
          "milestone": milestone.rawValue,
          "timestamp": mark.date.ISO8601Format(.init(includingFractionalSeconds: true)),
          "uptime": mark.uptime,
          "secondsBeforeCapture": captureUptime - mark.uptime,
          "mainThread": mark.mainThread,
          "availableMemoryBytes": mark.availableMemoryBytes,
          "thermalPressure": mark.thermalPressure.rawValue,
        ]
      },
    ]
    if let launchApplicationState = storage.launchApplicationState {
      context["launchApplicationState"] = launchApplicationState
    }
    if let prewarmed = storage.prewarmed {
      context["prewarmed"] = prewarmed
    }
    return context
  }
}
