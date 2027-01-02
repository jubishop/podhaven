// Copyright Justin Bishop, 2025

public actor Counter {
  public private(set) var maxValue: Int
  public private(set) var value: Int

  public func callAsFunction(_ newValue: Int) {
    set(to: newValue)
  }

  public init(initialValue: Int = 0) {
    value = initialValue
    maxValue = initialValue
  }

  public func wait(for expected: Int) async throws {
    try await Wait.until(
      { await self.value == expected },
      { "Counter value is \(await self.value), expected \(expected)" }
    )
  }

  public func increment() {
    set(to: value + 1)
  }

  private func set(to newValue: Int) {
    value = newValue
    maxValue = max(maxValue, value)
  }
}
