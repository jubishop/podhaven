// Copyright Justin Bishop, 2026

import FactoryKit
import FactoryTesting
import Foundation
import Testing

@testable import PodHaven

@Suite("of Debouncer tests", .container)
@MainActor struct DebouncerTests {
  @DynamicInjected(\.sleeper) private var sleeper

  private var fakeSleeper: FakeSleeper { sleeper as! FakeSleeper }

  @Test("a burst of changes fires onChange once with the latest value")
  func burstFiresOnceWithLatestValue() async throws {
    let duration = Duration.milliseconds(500)
    let fired = ThreadSafe<[String]>([])
    let debouncer = Debouncer(initialValue: "", debounceDuration: duration) { value in
      fired { $0.append(value) }
    }

    debouncer.currentValue = "gro"
    try await fakeSleeper.waitForRequestedSleeps(for: duration, count: 1)
    debouncer.currentValue = "growth"
    try await fakeSleeper.waitForRequestedSleeps(for: duration, count: 2)
    #expect(debouncer.debouncedValue == "")

    await fakeSleeper.advanceTime(by: duration)

    try await Wait.until(
      { fired() == ["growth"] },
      { "Expected one onChange for \"growth\", got \(fired())" }
    )
    #expect(debouncer.currentValue == "growth")
    #expect(debouncer.debouncedValue == "growth")
  }
}
