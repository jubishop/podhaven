// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
public import Observation

@Observable @MainActor
public final class Debouncer<Value: Equatable & Sendable> {
  // MARK: - Dependencies

  @ObservationIgnored @DynamicInjected(\.sleeper) private var sleeper

  // MARK: - Configuration

  @ObservationIgnored public var debounceDuration: Duration
  private let onChange: @MainActor (Value) async -> Void

  // MARK: - State

  public var currentValue: Value {
    didSet {
      guard currentValue != oldValue else { return }
      debounce()
    }
  }
  public private(set) var debouncedValue: Value

  @ObservationIgnored private lazy var debounceAction = Debounce(duration: debounceDuration)

  // MARK: - Initialization

  public init(
    initialValue: Value,
    debounceDuration: Duration = .zero,
    onChange: @escaping @MainActor (Value) async -> Void
  ) {
    self.currentValue = initialValue
    self.debouncedValue = initialValue
    self.debounceDuration = debounceDuration
    self.onChange = onChange
  }

  // MARK: - Private Helpers

  private func debounce() {
    let value = currentValue
    debounceAction { [weak self] in
      guard let self else { return }
      await applyDebouncedValue(value)
    }
  }

  private func applyDebouncedValue(_ value: Value) async {
    guard debouncedValue != value else { return }
    debouncedValue = value
    await onChange(value)
  }
}
