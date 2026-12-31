// Copyright Justin Bishop, 2026

import FactoryKit
import FactoryTesting
import Foundation
import Semaphore
import Testing

@testable import PodHaven

@Suite("of Debounce tests", .container)
struct DebounceTests {
  @DynamicInjected(\.sleeper) private var sleeper

  private var fakeSleeper: FakeSleeper { sleeper as! FakeSleeper }

  // Without generation tracking on `state.task`, the outer task's defer
  // clears the storage and clobbers the inner schedule's entry — the inner
  // task's Task reference still fires, but cancel() can no longer reach it.
  @Test("a recursive schedule survives the outer task's defer")
  func recursiveScheduleSurvivesOuterTaskCompletionDefer() async throws {
    let debounce = Debounce(duration: .milliseconds(500))
    let aFired = ThreadSafe<Bool>(false)
    let bFired = ThreadSafe<Bool>(false)

    debounce {
      aFired(true)
      debounce { bFired(true) }
    }

    // Outer task parks on its 500ms sleep.
    try await fakeSleeper.waitForSleepRequests(count: 1)

    // Fire the outer's sleep. The continuation resumes asynchronously, so the
    // outer body may not have run yet when this returns.
    await fakeSleeper.advanceTime(by: .milliseconds(500))

    // Synchronize on aFired before probing further state — guarantees the
    // outer body finished `aFired(true)` and ran `debounce { bFired(true) }`
    // without depending on a fixed yield budget (which can starve under
    // parallel-suite load).
    try await Wait.until(
      { aFired() == true },
      { "Expected the outer action to set aFired." }
    )

    // The outer body's recursive schedule queued an inner task; wait for it
    // to register its 500ms sleep before cancelling.
    try await fakeSleeper.waitForSleepRequests(count: 1)

    // cancel() must reach the inner task. Under the bug, state.task was
    // cleared by outer's defer and cancel() would return false.
    #expect(debounce.cancel() == true)

    // Cancellation ends the inner sleep at once. Under the bug the inner sleep
    // was never cancelled, so fire it to let that inner task run its action.
    await fakeSleeper.advanceTime(by: .milliseconds(500))

    // Under the fix the cancelled inner task returns through its guard
    // without running action(); bFired stays false. Under the bug the inner
    // task is unreachable from cancel() and its action fires, flipping
    // bFired. Bound the wait so the bug has a chance to manifest before we
    // declare the test green.
    let bRan: Bool
    do {
      try await Wait.until(
        maxAttempts: 50,
        countLatePolls: true,
        delay: .milliseconds(20),
        { bFired() == true },
        { "" }
      )
      bRan = true
    } catch TestError.waitUntilFailure {
      bRan = false
    }
    #expect(bRan == false, "Inner action should not have run after cancel().")
  }

  // Without storing the task in the same critical section as the gen bump, a
  // zero-duration body can complete and run its defer before the handle is
  // published — leaving a completed task lodged in `state.task`.
  @Test("a zero-duration debounce reports no in-flight work after the action completes")
  func zeroDurationClearsInFlightAfterAction() async throws {
    let debounce = Debounce(duration: .zero)
    let fired = ThreadSafe<Bool>(false)

    debounce { fired(true) }

    try await Wait.until(
      { fired() == true },
      { "Expected the zero-duration action to fire." }
    )
    for _ in 0..<10 { await Task.yield() }

    #expect(debounce.cancel() == false)
  }

  @Test("a trigger cancels a running action by default")
  func triggerCancelsRunningActionByDefault() async throws {
    let debounce = Debounce(duration: .milliseconds(500))
    let gate = AsyncSemaphore(value: 0)
    let started = ThreadSafe(false)
    let firstWasCancelled = ThreadSafe<Bool?>(nil)
    let secondRan = ThreadSafe(false)

    debounce {
      started(true)
      await gate.wait()
      firstWasCancelled(Task.isCancelled)
    }
    try await fakeSleeper.waitForSleepRequests(count: 1)
    await fakeSleeper.advanceTime(by: .milliseconds(500))
    try await Wait.until({ started() }, { "Expected the first action to start." })

    debounce { secondRan(true) }
    try await fakeSleeper.waitForSleepRequests(count: 1)
    gate.signal()
    try await Wait.until(
      { firstWasCancelled() != nil },
      { "Expected the first action to finish." }
    )
    #expect(firstWasCancelled() == true)

    await fakeSleeper.advanceTime(by: .milliseconds(500))
    try await Wait.until({ secondRan() }, { "Expected the second action to run." })
  }

  @Test("triggers during a running action let it finish, then rerun the latest once")
  func triggersDuringRunningActionRerunLatestOnce() async throws {
    let debounce = Debounce(
      duration: .milliseconds(500),
      runningActionPolicy: .finishThenRerun
    )
    let gate = AsyncSemaphore(value: 0)
    let started = ThreadSafe(false)
    let firstWasCancelled = ThreadSafe<Bool?>(nil)
    let ran = ThreadSafe<[String]>([])

    debounce {
      started(true)
      await gate.wait()
      firstWasCancelled(Task.isCancelled)
    }
    try await fakeSleeper.waitForSleepRequests(count: 1)
    await fakeSleeper.advanceTime(by: .milliseconds(500))
    try await Wait.until({ started() }, { "Expected the first action to start." })

    debounce { ran { $0.append("second") } }
    debounce { ran { $0.append("third") } }
    #expect(fakeSleeper.pendingCount() == 0, "No rerun should arm while the action runs.")

    gate.signal()
    try await Wait.until(
      { firstWasCancelled() != nil },
      { "Expected the first action to finish." }
    )
    #expect(firstWasCancelled() == false)

    // The rerun waits out a full sleep before it runs.
    try await fakeSleeper.waitForSleepRequests(count: 1)
    #expect(ran().isEmpty)
    await fakeSleeper.advanceTime(by: .milliseconds(500))
    try await Wait.until({ !ran().isEmpty }, { "Expected the rerun to run." })
    try await Wait.until({ !debounce.cancel() }, { "Expected the rerun to settle." })
    #expect(ran() == ["third"])
    #expect(fakeSleeper.pendingCount() == 0)
  }

  @Test(
    "cancel() cancels a running action, drops its pending rerun, and goes idle",
    .timeLimit(.minutes(1))
  )
  func cancelStopsRunningActionAndDropsRerun() async throws {
    let debounce = Debounce(
      duration: .milliseconds(500),
      runningActionPolicy: .finishThenRerun
    )
    let gate = AsyncSemaphore(value: 0)
    let started = ThreadSafe(false)
    let firstWasCancelled = ThreadSafe<Bool?>(nil)
    let rerunRan = ThreadSafe(false)
    let idleTrigger = AsyncLatch<String>()

    debounce {
      started(true)
      await gate.wait()
      firstWasCancelled(Task.isCancelled)
    } onIdle: {
      idleTrigger.open("first")
    }
    try await fakeSleeper.waitForSleepRequests(count: 1)
    await fakeSleeper.advanceTime(by: .milliseconds(500))
    try await Wait.until({ started() }, { "Expected the first action to start." })

    debounce {
      rerunRan(true)
    } onIdle: {
      idleTrigger.open("second")
    }
    #expect(debounce.cancel() == true)
    gate.signal()
    try await Wait.until(
      { firstWasCancelled() != nil },
      { "Expected the first action to finish." }
    )
    #expect(firstWasCancelled() == true)

    // A rerun armed after the cancel would keep cancel() reporting work.
    try await Wait.until(
      { !debounce.cancel() },
      { "Expected no rerun after cancel(), but the debounce still has work." }
    )
    #expect(fakeSleeper.pendingCount() == 0)
    #expect(rerunRan() == false)
    #expect(try await idleTrigger.wait() == "second")
  }

  // Backgrounding cancels a running rebuild and foregrounding retriggers it
  // while the cancelled action may still be finishing.
  @Test("a trigger after cancel() arms afresh while the cancelled action finishes")
  func triggerAfterCancelArmsWhileCancelledActionFinishes() async throws {
    let debounce = Debounce(
      duration: .milliseconds(500),
      runningActionPolicy: .finishThenRerun
    )
    let gate = AsyncSemaphore(value: 0)
    let started = ThreadSafe(false)
    let secondRan = ThreadSafe(false)

    debounce {
      started(true)
      await gate.wait()
    }
    try await fakeSleeper.waitForSleepRequests(count: 1)
    await fakeSleeper.advanceTime(by: .milliseconds(500))
    try await Wait.until({ started() }, { "Expected the first action to start." })

    #expect(debounce.cancel() == true)
    debounce { secondRan(true) }
    try await fakeSleeper.waitForSleepRequests(count: 1)
    await fakeSleeper.advanceTime(by: .milliseconds(500))
    try await Wait.until(
      { secondRan() },
      { "Expected the trigger after cancel() to run without waiting on the cancelled action." }
    )
    gate.signal()
  }
}
