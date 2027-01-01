// Copyright Justin Bishop, 2025

public import FactoryKit
import Foundation
public import IdentifiedCollections
public import Synchronization

// Inlinable, so that other modules still specialize it for the type they guard.
public final class ThreadSafe<Type: ~Copyable>: Sendable {
  @usableFromInline let mutex: Mutex<Type>

  @inlinable public init(_ initialValue: consuming sending Type) {
    mutex = Mutex<Type>(initialValue)
  }
}

// MARK: - Core Operations

extension ThreadSafe where Type: Copyable {
  @inlinable public borrowing func callAsFunction() -> Type {
    mutex.withLock { $0 }
  }
}

extension ThreadSafe where Type: Sendable & Copyable {
  @discardableResult
  @inlinable public borrowing func callAsFunction(_ newValue: Type) -> Type {
    mutex.withLock {
      $0 = newValue
      return newValue
    }
  }
}

extension ThreadSafe {
  @discardableResult
  @inlinable public borrowing func callAsFunction<Result: ~Copyable>(
    _ operation: (inout sending Type) throws -> sending Result
  ) rethrows -> Result {
    try mutex.withLock(operation)
  }
}

// MARK: - Subscript Support for Collections

extension ThreadSafe where Type: Collection, Type.Index: Sendable, Type.Element: Copyable {
  @inlinable public subscript(index: Type.Index) -> Type.Element {
    mutex.withLock { $0[index] }
  }
}

extension ThreadSafe
where Type: MutableCollection, Type.Index: Sendable, Type.Element: Sendable & Copyable {
  @inlinable public subscript(index: Type.Index) -> Type.Element {
    get {
      mutex.withLock { $0[index] }
    }
    set {
      mutex.withLock { $0[index] = newValue }
    }
  }
}

// MARK: - Subscript Support for Dictionaries

extension ThreadSafe {
  @inlinable public subscript<Key, Value>(key: Key) -> Value?
  where Type == [Key: Value], Key: Sendable, Value: Copyable {
    mutex.withLock { $0[key] }
  }

  @inlinable public subscript<Key, Value>(key: Key) -> Value?
  where Type == [Key: Value], Key: Sendable, Value: Sendable & Copyable {
    get {
      mutex.withLock { $0[key] }
    }
    set {
      mutex.withLock { $0[key] = newValue }
    }
  }
}

// MARK: - Subscript Support for IdentifiedArray

extension ThreadSafe {
  @inlinable public subscript<ID, Element>(id id: ID) -> Element?
  where Type == IdentifiedArray<ID, Element>, ID: Hashable & Sendable, Element: Copyable {
    mutex.withLock { $0[id: id] }
  }

  @inlinable public subscript<ID, Element>(id id: ID) -> Element?
  where Type == IdentifiedArray<ID, Element>, ID: Hashable & Sendable, Element: Sendable & Copyable
  {
    get {
      mutex.withLock { $0[id: id] }
    }
    set {
      mutex.withLock { $0[id: id] = newValue }
    }
  }
}

// MARK: - PersistedThreadSafe

// Use instead of PersistedBroadcast when SwiftUI observation and
// AsyncStream are not needed — just thread-safe read/write with persistence.
@propertyWrapper
public struct PersistedThreadSafe<T: DefaultsStorable>: Sendable {
  private let storage: ThreadSafe<T>
  private let key: String
  private let store: any KeyValueStore

  public init(
    wrappedValue: T,
    _ key: String,
    store: any KeyValueStore = Container.shared.standardDefaults()
  ) {
    self.key = key
    self.store = store
    storage = ThreadSafe(
      T.load(from: store, forKey: key) ?? wrappedValue
    )
  }

  public var wrappedValue: T {
    get { storage() }
    nonmutating set {
      storage { currentValue in
        guard currentValue != newValue else { return }
        currentValue = newValue
        newValue.store(to: store, forKey: key)
      }
    }
  }

  public var projectedValue: PersistedThreadSafe<T> { self }

  @discardableResult
  public func update<Result>(_ operation: (inout T) -> Result) -> Result {
    storage { value in
      let previousValue = value
      let result = operation(&value)
      if value != previousValue {
        value.store(to: store, forKey: key)
      }
      return result
    }
  }

  // Use when another process may have written to the same store.
  public func refresh() {
    if let loaded = T.load(from: store, forKey: key) {
      storage(loaded)
    }
  }
}
