// Copyright Justin Bishop, 2025

public import FactoryKit
import Foundation
public import PodHavenData
import PodHavenKit

extension Container {
  public var fakeSleeper: Factory<FakeSleeper> {
    Factory(self) { FakeSleeper() }.scope(.cached)
  }
}

// Each sleep stays pending until time advances past it. Like `Task.sleep`, a
// cancelled sleep throws `CancellationError` at once and stops being pending,
// as does every sleep once the test's time has ended.
public actor FakeSleeper: Sleepable {
  private struct SleepRequest {
    let id: UUID
    let duration: Duration
    let wakeTime: Duration
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct State {
    var ended = false
    var currentTime: Duration = .zero
    var requests: [SleepRequest] = []
    var requestedDurations: [Duration] = []
  }

  // Lock-protected rather than actor-isolated so a cancellation handler can
  // remove its request synchronously, and so waitForSleepRequests can poll
  // without competing for actor access: a higher-priority polling loop would
  // otherwise starve a lower-priority task registering its sleep request.
  private let state = ThreadSafe(State())
  // Changes after each request becomes pending. Written outside `state`, which a
  // cancelled sleep's handler takes.
  private let pendingRequests = Broadcast(0)

  public nonisolated func pendingCount() -> Int {
    state { $0.requests.count }
  }

  public nonisolated func pendingDurations() -> [Duration] {
    state { $0.requests.map(\.duration) }
  }

  // Counts every sleep requested for `duration`, including ones that have since
  // ended or were cancelled, so a test can tell when a re-armed sleep replaced another.
  public nonisolated func requestedCount(for duration: Duration) -> Int {
    state { $0.requestedDurations.count { $0 == duration } }
  }

  public func sleep(for duration: Duration) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        let cancelled = state { state in
          state.requestedDurations.append(duration)
          guard !Task.isCancelled, !state.ended else { return true }
          let wakeTime = state.currentTime + duration
          let request = SleepRequest(
            id: id,
            duration: duration,
            wakeTime: wakeTime,
            continuation: continuation
          )
          let insertionIndex = state.requests.firstIndex { $0.wakeTime > wakeTime }
          state.requests.insert(request, at: insertionIndex ?? state.requests.endIndex)
          return false
        }
        if cancelled {
          continuation.resume(throwing: CancellationError())
        } else {
          pendingRequests.update { $0 += 1 }
        }
      }
    } onCancel: {
      let request = state { state -> SleepRequest? in
        guard let index = state.requests.firstIndex(where: { $0.id == id }) else { return nil }
        return state.requests.remove(at: index)
      }
      request?.continuation.resume(throwing: CancellationError())
    }
  }

  public func advanceTime(by duration: Duration) {
    let due = state { state -> [SleepRequest] in
      state.currentTime += duration
      let dueCount = state.requests.prefix { $0.wakeTime <= state.currentTime }.count
      let due = Array(state.requests.prefix(dueCount))
      state.requests.removeFirst(dueCount)
      return due
    }
    for request in due {
      request.continuation.resume(returning: ())
    }
  }

  // Ends the test's time, so no task sleeps past the end of its test.
  public nonisolated func end() {
    let pending = state { state in
      state.ended = true
      defer { state.requests = [] }
      return state.requests
    }
    for request in pending {
      request.continuation.resume(throwing: CancellationError())
    }
  }

  // Counts any task's sleeps, so where another task may be asleep, wait by duration.
  public nonisolated func waitForSleepRequests(count: Int) async throws {
    try await Wait.until(
      { self.pendingCount() >= count },
      { "Expected \(count) sleep requests, but got \(self.pendingCount())" }
    )
  }

  // Awaits the requests instead of a poll budget, so callers need a time limit.
  public nonisolated func awaitSleepRequests(count: Int = 1) async throws {
    for await _ in pendingRequests.stream() where pendingCount() >= count {
      return
    }
    throw WaitError.conditionUnmet(
      "Expected \(count) sleep requests, but got \(pendingCount())"
    )
  }

  public nonisolated func waitForSleepRequests(for duration: Duration, count: Int = 1) async throws
  {
    try await Wait.until(
      { self.pendingDurations().count { $0 == duration } >= count },
      {
        "Expected \(count) sleep requests for \(duration), got \(self.pendingDurations())"
      }
    )
  }

  // Returns the pending durations once they hold still for `stableRounds` polls,
  // so a check that nothing is asleep runs after work already started has
  // requested any sleep it was going to.
  public nonisolated func settledPendingDurations(stableRounds: Int = 10) async throws -> [Duration]
  {
    let progress = ThreadSafe<(pending: [Duration], stable: Int)>(([], 0))
    try await Wait.until(
      {
        let pending = self.pendingDurations()
        return progress { box in
          box = box.pending == pending ? (pending, box.stable + 1) : (pending, 0)
          return box.stable >= stableRounds
        }
      },
      { "Pending sleeps kept changing: \(self.pendingDurations())" }
    )
    return progress().pending
  }

  public nonisolated func waitForRequestedSleeps(for duration: Duration, count: Int) async throws {
    try await Wait.until(
      { self.requestedCount(for: duration) >= count },
      {
        "Expected \(count) requested sleeps for \(duration), got \(self.requestedCount(for: duration))"
      }
    )
  }
}
