// Copyright Justin Bishop, 2026

import Foundation
import Testing

@testable import PodHaven

@Suite("of Task.valueUnlessCancelled tests", .timeLimit(.minutes(5)))
struct TaskValueUnlessCancelledTests {
  @Test("returns the task's value")
  func returnsValue() async throws {
    let task = Task { 42 }
    #expect(try await task.valueUnlessCancelled() == 42)
  }

  @Test("rethrows the task's error")
  func rethrowsError() async throws {
    let task = Task { throw TestError.simulatedFailure }
    await #expect(throws: TestError.self) { try await task.valueUnlessCancelled() }
  }

  @Test("cancelling the waiter ends the wait on a task that ignores cancellation")
  func cancellationEndsWait() async throws {
    let hold = CallHold()
    hold.hold()
    defer { hold.release() }
    let hung = Task { await hold.park() }
    try await hold.awaitParked()

    let waiter = Task { try await hung.valueUnlessCancelled() }
    waiter.cancel()

    await #expect(throws: CancellationError.self) { try await waiter.value }
    #expect(hung.isCancelled)
  }
}
