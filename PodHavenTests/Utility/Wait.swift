// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import Foundation
import Tagged
import Testing

@testable import PodHaven

// Polls keep the caller's priority unless `priority` sets another, since the work
// that a block starts, such as a database observation's task, inherits it, and
// a busy host can leave .background work waiting past any budget. Use
// completion signals for low-priority workers.
//
// A busy test host holds up the awaited work, which mostly needs the main
// actor, while polls go on. So only polls on time count toward `maxAttempts`,
// up to `limit`. A check that something never happens expects its wait to run
// out, so it counts late polls too, or a busy host could hold it to the limit.
enum Wait {
  static let limit: Duration = .seconds(300)

  // The most times its requested delay that a poll on time can take.
  private static let onTimeFactor = 2

  @discardableResult
  static func forValue<T: Sendable>(
    maxAttempts: Int = 1000,
    delay: Duration = .milliseconds(10),
    priority: TaskPriority? = nil,
    _ block: @Sendable @escaping () async throws -> T?
  ) async throws -> T {
    let value = try await poll(
      maxAttempts: maxAttempts,
      delay: delay,
      priority: priority,
      block
    )
    guard let value else { throw TestError.waitForValueFailure(String(describing: T.self)) }
    return value
  }

  static func until(
    maxAttempts: Int = 1000,
    countLatePolls: Bool = false,
    delay: Duration = .milliseconds(10),
    priority: TaskPriority? = nil,
    _ block: @Sendable @escaping () async throws -> Bool,
    _ errorMessage: @Sendable @escaping () async throws -> String
  ) async throws {
    let met: Void? = try await poll(
      maxAttempts: maxAttempts,
      countLatePolls: countLatePolls,
      delay: delay,
      priority: priority
    ) {
      try await block() ? () : nil
    }
    guard met != nil else { throw TestError.waitUntilFailure(try await errorMessage()) }
  }

  // Returns the block's first value, or nil once the polls run out. A poll is on time when its
  // delay ends promptly and the main actor answers during it.
  static func poll<T: Sendable, C: Clock>(
    maxAttempts: Int = 1000,
    countLatePolls: Bool = false,
    delay: Duration = .milliseconds(10),
    priority: TaskPriority? = nil,
    clock: C = ContinuousClock(),
    askMainActor: @Sendable @escaping (@Sendable @escaping () -> Void) -> Void = { answer in
      DispatchQueue.main.async(execute: answer)
    },
    _ block: @Sendable @escaping () async throws -> T?
  ) async throws -> T? where C.Duration == Duration {
    try await withThrowingTaskGroup(of: T?.self) { group in
      group.addTask(priority: priority) {
        let start = clock.now
        let answered = ThreadSafe(true)
        var attempts = 0
        while true {
          if let value = try await block() { return value }
          guard attempts < maxAttempts, start.duration(to: clock.now) < limit else { return nil }

          // Asking again before an answer would only lengthen the main actor's backlog.
          if answered() {
            answered(false)
            askMainActor { answered(true) }
          }
          let slept = try await clock.measure { try await clock.sleep(for: delay) }
          let onTime = answered() && slept <= delay * onTimeFactor
          if onTime || countLatePolls { attempts += 1 }
        }
      }
      return try await group.next()!
    }
  }
}
