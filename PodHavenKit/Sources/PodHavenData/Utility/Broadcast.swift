// Copyright Justin Bishop, 2026

public import FactoryKit
import Foundation
public import Observation
public import PodHavenKit
public import SwiftUI

// MARK: - BroadcastDuplicatePolicy

// Decides whether a write that produces an equal value still wakes observers.
// `.equatable` (the default for Equatable values) suppresses no-op writes;
// `.notifyAlways` is required for values whose `==` is not full observable
// equality — e.g. `OnDeck`, whose `==` ignores the `artwork`/`maxPlaybackTime`
// that `StateManager` mutates in place.
public enum BroadcastDuplicatePolicy<T: Sendable>: Sendable {
  case notifyAlways
  case suppressDuplicates(@Sendable (T, T) -> Bool)

  fileprivate var isDuplicate: (@Sendable (T, T) -> Bool)? {
    switch self {
    case .notifyAlways: nil
    case .suppressDuplicates(let isDuplicate): isDuplicate
    }
  }
}

extension BroadcastDuplicatePolicy where T: Equatable {
  public static var equatable: Self { .suppressDuplicates { $0 == $1 } }
}

// MARK: - Broadcast

// A thread-safe, observable value holder that broadcasts changes to multiple
// async stream consumers and SwiftUI views.
//
// Observation timing is thread-conditional: a write on the main actor notifies
// SwiftUI observers synchronously (matching the standard Observation contract,
// so List edits land within the gesture transaction); a write off the main
// actor notifies on the next main-actor turn, since it can't reach the main
// actor synchronously. `onChange` runs synchronously inside the write's
// delivery section, so it sees writes in the order they apply; it must not
// write to the same broadcast.
//
// Usage:
// ```swift
// let broadcast = Broadcast<Int>(0)
//
// // Read current value (also registers SwiftUI observation)
// print(broadcast.current) // 0
//
// // Consumer (async stream)
// Task {
//   for await value in broadcast.stream() {
//     print("Received: \(value)")
//   }
// }
//
// // Replace value entirely
// broadcast.new(42)
//
// // Update value in place
// broadcast.update { $0 += 1 }
// ```
public final class Broadcast<T: Sendable>: Sendable, Observable {
  private let registrar = ObservationRegistrar()
  private let state: ThreadSafe<State>
  // Orders yields and `onChange` across writers. Never yield under `state`: a stream's
  // termination handler takes it while holding the cancelled consumer's task
  // lock, which resuming that consumer also needs.
  private let delivery = ThreadSafe(())
  private let onChange: (@Sendable (T) -> Void)?
  private let duplicatePolicy: BroadcastDuplicatePolicy<T>

  private struct State: Sendable {
    var current: T
    var continuations: [UUID: AsyncStream<T>.Continuation] = [:]
  }

  // MARK: - Initialization

  // Designated initializer with an explicit policy. The convenience
  // initializers below supply the per-type default — `.equatable` for
  // Equatable values, `.notifyAlways` otherwise — so most callers omit it.
  public init(
    _ initialValue: T,
    policy: BroadcastDuplicatePolicy<T>,
    onChange: (@Sendable (T) -> Void)? = nil
  ) {
    state = ThreadSafe(State(current: initialValue))
    duplicatePolicy = policy
    self.onChange = onChange
  }

  // A non-Equatable value can't be compared, so it always notifies.
  public convenience init(_ initialValue: T, onChange: (@Sendable (T) -> Void)? = nil) {
    self.init(initialValue, policy: .notifyAlways, onChange: onChange)
  }

  // MARK: - Current Value

  // Reading registers observation for SwiftUI views.
  public var current: T {
    registrar.access(self, keyPath: \.current)
    return state().current
  }

  // Current value without Observation tracking — for hot paths that must not
  // register SwiftUI dependencies (e.g. swift-log sync policy on worker threads).
  public var value: T {
    state().current
  }

  // MARK: - Broadcasting

  public func new(_ value: T) {
    write { $0 = value }
  }

  public func update(_ transform: (inout T) -> Void) {
    write(transform)
  }

  // The duplicate check runs inside the state lock so the compare and the
  // mutation stay atomic — an outside check would race a concurrent writer.
  // `previous` is snapshotted only when the policy needs it, so a
  // `.notifyAlways` broadcast keeps mutating in place without an extra copy.
  private func write(_ transform: (inout T) -> Void) {
    let isDuplicate = duplicatePolicy.isDuplicate
    let delivered: Bool = delivery { _ in
      let written: (value: T, continuations: [AsyncStream<T>.Continuation])? = state { state in
        if let isDuplicate {
          let previous = state.current
          transform(&state.current)
          guard !isDuplicate(previous, state.current) else { return nil }
        } else {
          transform(&state.current)
        }
        return (state.current, Array(state.continuations.values))
      }
      guard let written else { return false }
      for continuation in written.continuations {
        continuation.yield(written.value)
      }
      onChange?(written.value)
      return true
    }
    guard delivered else { return }
    notifyObservers()
  }

  // Notify SwiftUI observers. A main-actor write notifies synchronously so the
  // change lands within the current main-actor turn — matching the standard
  // Observation contract and letting SwiftUI List edits (.onMove/.onDelete)
  // observe the bound collection inside the gesture transaction. An off-main
  // write can't synchronously touch the main actor, so it hops there on the
  // next turn.
  private func notifyObservers() {
    if Thread.isMainThread {
      MainActor.assumeIsolated {
        registrar.withMutation(of: self, keyPath: \.current) {}
      }
    } else {
      Task { @MainActor [weak self] in
        guard let self else { return }
        registrar.withMutation(of: self, keyPath: \.current) {}
      }
    }
  }

  // MARK: - Streaming

  // Yields the current value immediately, then every future update.
  // Callers that don't want the bootstrap emit can chain `.dropFirst()`.
  public func stream() -> AsyncStream<T> {
    let id = UUID()

    return AsyncStream { continuation in
      delivery { _ in
        let current = state { state in
          state.continuations[id] = continuation
          return state.current
        }
        continuation.yield(current)
      }

      continuation.onTermination = { [weak self] _ in
        guard let self else { return }
        self.state { _ = $0.continuations.removeValue(forKey: id) }
      }
    }
  }

  // MARK: - Binding

  // A SwiftUI two-way binding. The setter routes through `new`, so it honors
  // the broadcast's duplicate policy.
  public var binding: Binding<T> {
    Binding(get: { self.current }, set: { self.new($0) })
  }
}

// MARK: - Equatable Default

extension Broadcast where T: Equatable {
  // Equatable values deduplicate no-op writes by default. Overload resolution
  // prefers this over the unconstrained initializer whenever `T: Equatable`.
  public convenience init(_ initialValue: T, onChange: (@Sendable (T) -> Void)? = nil) {
    self.init(initialValue, policy: .equatable, onChange: onChange)
  }
}

// MARK: - Broadcasted

// Property wrapper that pairs a Broadcast with a clean read API.
// `wrappedValue` returns the current value (with SwiftUI observation),
// `projectedValue` ($property) exposes the Broadcast for .new(), .update(), .stream().
@propertyWrapper
public struct Broadcasted<T: Sendable>: Sendable {
  private let broadcast: Broadcast<T>

  // Non-Equatable value: Broadcast's default policy is `.notifyAlways`.
  public init(wrappedValue: T) {
    broadcast = Broadcast(wrappedValue)
  }

  public var wrappedValue: T {
    broadcast.current
  }

  public var projectedValue: Broadcast<T> {
    broadcast
  }
}

extension Broadcasted where T: Equatable {
  // Equatable value: Broadcast's default policy is `.equatable`.
  public init(wrappedValue: T) {
    broadcast = Broadcast(wrappedValue)
  }

  // Opt out (or supply a custom policy) for Equatable values whose `==` is not
  // full observable equality. Retained as a general capability even though
  // `onDeck` is currently its only caller.
  public init(wrappedValue: T, duplicates policy: BroadcastDuplicatePolicy<T>) {
    broadcast = Broadcast(wrappedValue, policy: policy)
  }
}

// MARK: - PersistedBroadcast

// Property wrapper that pairs a Broadcast with UserDefaults persistence.
// Every mutation auto-persists via the onChange callback.
// In test context, uses injected FakeKeyValueStore to prevent cross-test contamination.
@propertyWrapper
public struct PersistedBroadcast<T: DefaultsStorable>: Sendable {
  private let broadcast: Broadcast<T>

  public init(
    wrappedValue: T,
    _ key: String,
    store: any KeyValueStore = Container.shared.standardDefaults(),
    onChange: (@Sendable (T) -> Void)? = nil
  ) {
    broadcast = Broadcast(T.load(from: store, forKey: key) ?? wrappedValue) {
      $0.store(to: store, forKey: key)
      onChange?($0)
    }
  }

  // Shows a broadcast that another owner persists.
  public init(_ broadcast: Broadcast<T>) {
    self.broadcast = broadcast
  }

  public var wrappedValue: T {
    get { broadcast.current }
    nonmutating set { broadcast.new(newValue) }
  }

  public var projectedValue: Broadcast<T> {
    broadcast
  }
}
