// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import Logging
import PodHavenKit

private enum BackgroundTaskRegistrationState: Sendable {
  case registering
  case registered
  case failed
}

extension Container {
  fileprivate var backgroundTaskRegistrationStates:
    Factory<ThreadSafe<[String: BackgroundTaskRegistrationState]>>
  {
    Factory(self) { ThreadSafe([:]) }.scope(.cached)
  }
}

public enum BackgroundTaskSchedulingMode: Sendable {
  case periodic
  case onDemand(hasWork: @Sendable () -> Bool)
}

public enum BackgroundTaskExpirationBehavior: Sendable {
  case completeImmediately
  case awaitCancellation
}

public struct BackgroundTaskScheduler: Sendable {
  public typealias Completion = @Sendable (Bool) -> Void

  public struct ExecutionContext: Sendable {
    fileprivate enum Expiration: Sendable {
      case active
      case expired
    }

    fileprivate let expiration = ThreadSafe(Expiration.active)

    public var isExpired: Bool { expiration() == .expired }
  }

  private enum ExecutionState: Sendable {
    case waiting
    case running(Task<Void, Never>)
    case expired
    case completed(Bool)
  }

  @DynamicInjected(\.bgTaskScheduler) private var bgTaskScheduler
  @DynamicInjected(\.launchTimeline) private var launchTimeline
  @DynamicInjected(\.backgroundTaskRegistrationStates) private var registrationStates
  @DynamicInjected(\.taskPriority) private var taskPriority

  private static let log = Log.as(LogSubsystem.App.backgroundTaskScheduler)

  private let identifier: String
  private let cadence: Duration
  private let taskType: BackgroundTaskType
  private let executionPriority: TaskPriority
  private let schedulingMode: BackgroundTaskSchedulingMode
  private let expirationBehavior: BackgroundTaskExpirationBehavior
  private let activeExecutions = ThreadSafe<[UUID: Task<Void, Never>]>([:])

  private var executionName: String {
    identifier.components(separatedBy: ".").last ?? identifier
  }

  private var shouldSchedule: Bool {
    switch schedulingMode {
    case .periodic: true
    case .onDemand(let hasWork): hasWork()
    }
  }

  // MARK: - Helpers

  // For Debugging/Logging only.
  public static func formatPendingTasks(_ requests: [BackgroundTaskRequest]) -> String {
    requests.map { request in
      let date: String
      if let beginDate = request.earliestBeginDate {
        date = beginDate.formatted(date: .abbreviated, time: .shortened)
      } else {
        date = "none"
      }
      let type: String
      switch request.type {
      case .processing: type = "processing"
      case .appRefresh: type = "refresh"
      }
      return "  - \(request.identifier) (\(type), earliest: \(date))"
    }
    .joined(separator: "\n  ")
  }

  public init(
    identifier: String,
    cadence: Duration,
    taskType: BackgroundTaskType,
    executionPriority: TaskPriority,
    schedulingMode: BackgroundTaskSchedulingMode = .periodic,
    expirationBehavior: BackgroundTaskExpirationBehavior = .completeImmediately
  ) {
    self.identifier = identifier
    self.cadence = cadence
    self.taskType = taskType
    self.executionPriority = executionPriority
    self.schedulingMode = schedulingMode
    self.expirationBehavior = expirationBehavior

    Self.log.debug("BackgroundTaskScheduler with identifier: \(identifier)")
  }

  public func register(executionTask: @escaping @Sendable (Completion) async -> Void) {
    register { complete, _ in await executionTask(complete) }
  }

  public func register(
    executionTask: @escaping @Sendable (Completion, ExecutionContext) async -> Void
  ) {
    let shouldRegister = registrationStates { states in
      guard states[identifier] == nil else { return false }
      states[identifier] = .registering
      return true
    }
    guard shouldRegister else { return }

    Self.log.info("register() called for: \(identifier)")

    let success = bgTaskScheduler.register(
      forTaskWithIdentifier: identifier,
      using: nil
    ) { task in
      Self.log.debug("iOS is executing the background task: \(identifier)")
      launchTimeline.record(.began, of: executionName, kind: .bgTaskScheduler)

      let executionState = ThreadSafe(ExecutionState.waiting)
      let context = ExecutionContext()
      let complete: Completion = { [executionState, task] success in
        let completionResult: Bool? = executionState { state in
          switch state {
          case .waiting, .running:
            state = .completed(success)
            return success
          case .expired:
            state = .completed(false)
            return false
          case .completed:
            return nil
          }
        }
        if let completionResult {
          launchTimeline.record(.ended, of: executionName, kind: .bgTaskScheduler)
          task.setTaskCompleted(success: completionResult)
        }
      }

      task.setExpirationHandler {
        Self.log.debug("handle: expiration triggered, cancelling running task for: \(identifier)")
        launchTimeline.record(.expired, of: executionName, kind: .bgTaskScheduler)

        let expirationAction: (runningTask: Task<Void, Never>?, completesImmediately: Bool) =
          executionState { state in
            switch state {
            case .waiting:
              context.expiration(.expired)
              switch expirationBehavior {
              case .completeImmediately:
                state = .completed(false)
                return (nil, true)
              case .awaitCancellation:
                state = .expired
                return (nil, false)
              }
            case .running(let task):
              context.expiration(.expired)
              switch expirationBehavior {
              case .completeImmediately:
                state = .completed(false)
                return (task, true)
              case .awaitCancellation:
                state = .expired
                return (task, false)
              }
            case .expired, .completed:
              return (nil, false)
            }
          }
        if let runningTask = expirationAction.runningTask {
          runningTask.cancel()
        }
        if expirationAction.completesImmediately {
          launchTimeline.record(.ended, of: executionName, kind: .bgTaskScheduler)
          task.setTaskCompleted(success: false)
        }
      }

      scheduleNext()
      let startLatch = AsyncLatch<Void>()
      let executionToken = UUID()
      let runningTask = Task(priority: taskPriority(executionPriority)) {
        defer {
          activeExecutions { $0[executionToken] = nil }
        }
        do {
          try Task.checkCancellation()
          try await startLatch.wait()
          try Task.checkCancellation()
          await executionTask(complete, context)
        } catch is CancellationError {
          complete(false)
          return
        } catch {
          Self.log.caughtError("Failed to start background task \(identifier)", error)
          complete(false)
          return
        }
        if Task.isCancelled {
          complete(false)
        }
      }
      activeExecutions { $0[executionToken] = runningTask }
      let shouldCancelBeforeStart = executionState { state in
        switch state {
        case .waiting:
          state = .running(runningTask)
          return false
        case .expired, .completed(false):
          return true
        case .running:
          Assert.fatal("Background task \(identifier) installed its execution task twice")
        case .completed(true):
          Assert.fatal("Background task \(identifier) completed before execution was installed")
        }
      }
      if shouldCancelBeforeStart {
        runningTask.cancel()
      }
      startLatch.open()
    }

    registrationStates[identifier] = success ? .registered : .failed
    guard success else {
      Self.log.error("register failed for BackgroundTask: \(identifier)")
      return
    }

    Self.log.info("Registration for BackgroundTask: \(identifier) complete")
    scheduleNext()
  }

  public func cancelRunningTasks() {
    let tasks = Array(activeExecutions().values)
    for task in tasks { task.cancel() }
  }

  public func scheduleNext() {
    guard registrationStates[identifier] == .registered else { return }

    guard shouldSchedule else {
      bgTaskScheduler.cancel(taskRequestWithIdentifier: identifier)
      Self.log.debug("scheduleNext: no work for \(identifier), cancelled pending request")
      return
    }

    bgTaskScheduler.getPendingTaskRequests { requests in
      guard shouldSchedule else {
        bgTaskScheduler.cancel(taskRequestWithIdentifier: identifier)
        Self.log.debug("scheduleNext: work cleared for \(identifier), cancelled pending request")
        return
      }
      if requests.contains(where: { $0.identifier == identifier }) {
        Self.log.debug("scheduleNext: task already pending for \(identifier), skipping")
        return
      }

      let earliestBeginDate = Date.now.advanced(by: cadence.asTimeInterval)
      let request = BackgroundTaskRequest(
        identifier: identifier,
        type: taskType,
        earliestBeginDate: earliestBeginDate
      )

      bgTaskScheduler.submitTaskRequest(request) { error in
        if let error {
          Self.log.caughtError(
            "scheduleNext: failed to submit background task '\(identifier)'",
            error
          )
          return
        }

        // A cancel sent before the submission landed may have found nothing to cancel.
        guard shouldSchedule else {
          bgTaskScheduler.cancel(taskRequestWithIdentifier: identifier)
          Self.log.debug(
            "scheduleNext: work cleared while submitting \(identifier), cancelled request"
          )
          return
        }

        Self.log.debug(
          """
          scheduled next background task: \(identifier)
            cadence: \(cadence)
            earliest begin date: \(earliestBeginDate)
          """
        )
      }
    }
  }
}
