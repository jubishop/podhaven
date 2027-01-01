// Copyright Justin Bishop, 2026

import Foundation
import PodHavenKit
import PodHavenKitTesting
import Testing

@Suite("of polled wait tests")
struct WaitTests {
  // Time passes only while a poll sleeps, by the delay it asks for and `lateness` more.
  private struct PollClock: Clock {
    let lateness: Duration
    let start = ContinuousClock.now
    let minimumResolution: Duration = .nanoseconds(1)
    private let time = ThreadSafe<ContinuousClock.Instant?>(nil)

    init(lateness: Duration = .zero) {
      self.lateness = lateness
    }

    var now: ContinuousClock.Instant { time() ?? start }
    var elapsed: Duration { now - start }

    func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
      time(deadline + lateness)
    }
  }

  enum Starvation: CaseIterable {
    case lateSleeps, busyMainActor

    fileprivate var lateness: Duration { self == .lateSleeps ? .milliseconds(100) : .zero }

    func askMainActor(_ answer: @Sendable @escaping () -> Void) {
      if self == .lateSleeps { answer() }
    }
  }

  private static let attempts = 1000
  private static let delay: Duration = .milliseconds(10)
  private static let budget = delay * attempts

  @Test(
    "a wait on a starved host outlasts its budget and then passes",
    arguments: Starvation.allCases
  )
  func starvedWaitOutlastsBudget(starvation: Starvation) async throws {
    let clock = PollClock(lateness: starvation.lateness)
    let polls = ThreadSafe(0)
    let value = try await Wait.poll(
      maxAttempts: Self.attempts,
      delay: Self.delay,
      clock: clock,
      askMainActor: starvation.askMainActor
    ) {
      polls { $0 += 1 }
      return polls() > Self.attempts * 2 ? "arrived" : nil
    }
    #expect(value == "arrived")
    #expect(clock.elapsed >= Self.budget * 2)
  }

  @Test("work that a polled block starts keeps the waiting test's priority")
  func startedWorkKeepsPriority() async throws {
    let priority = try await Wait.forValue { await Task { Task.basePriority }.value }
    #expect(priority == Task.basePriority)
  }

  @Test("a wait whose polls run on time gives up after its budget")
  func pollsOnTimeSpendBudget() async throws {
    let clock = PollClock()
    let value = try await Wait.poll(
      maxAttempts: Self.attempts,
      delay: Self.delay,
      clock: clock,
      askMainActor: { answer in answer() },
      { nil as String? }
    )
    #expect(value == nil)
    #expect(clock.elapsed == Self.budget)
  }

  @Test("a wait on a starved host gives up at its limit", arguments: Starvation.allCases)
  func starvedWaitGivesUpAtLimit(starvation: Starvation) async throws {
    let clock = PollClock(lateness: starvation.lateness)
    let value = try await Wait.poll(
      maxAttempts: Self.attempts,
      delay: Self.delay,
      clock: clock,
      askMainActor: starvation.askMainActor
    ) {
      nil as String?
    }
    #expect(value == nil)
    #expect(clock.elapsed >= Wait.limit)
    #expect(clock.elapsed < Wait.limit + .seconds(1))
  }

  @Test(
    "a check that something never happens counts late polls",
    arguments: Starvation.allCases
  )
  func countingLatePollsKeepsWindow(starvation: Starvation) async throws {
    let clock = PollClock(lateness: starvation.lateness)
    let value = try await Wait.poll(
      maxAttempts: Self.attempts,
      countLatePolls: true,
      delay: Self.delay,
      clock: clock,
      askMainActor: starvation.askMainActor
    ) {
      nil as String?
    }
    #expect(value == nil)
    #expect(clock.elapsed == (Self.delay + starvation.lateness) * Self.attempts)
  }

  @Test("a wait that gives up throws what it waited for")
  func givingUpThrows() async throws {
    await #expect {
      try await Wait.until(maxAttempts: 0, { false }, { "Expected it" })
    } throws: { error in
      guard case WaitError.conditionUnmet("Expected it") = error else { return false }
      return true
    }
    await #expect {
      try await Wait.forValue(maxAttempts: 0) { nil as Int? }
    } throws: { error in
      guard case WaitError.noValue("Int") = error else { return false }
      return true
    }
  }
}
