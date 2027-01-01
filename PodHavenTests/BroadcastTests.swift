// Copyright Justin Bishop, 2026

import Foundation
import PodHavenKit
import PodHavenKitTesting
import SwiftUI
import Testing

@testable import PodHaven

@Suite("of Broadcast tests")
struct BroadcastTests {
  // The Observation contract notifies synchronously on the main actor, and
  // SwiftUI List edits (.onMove/.onDelete) require the bound collection's
  // change to be observed within the gesture transaction. A main-actor write
  // must wake observers before control returns, not a runloop turn later.
  @Test("notifies observers synchronously when mutated on the main actor")
  @MainActor func notifiesObserversSynchronouslyOnMain() {
    let broadcast = Broadcast<Int>(0)

    let notified = ThreadSafe(false)
    withObservationTracking {
      _ = broadcast.current
    } onChange: {
      notified(true)
    }

    broadcast.new(1)

    #expect(notified())
  }

  @Test("new(_:) suppresses re-publishes of an unchanged Equatable value")
  func newSuppressesIdenticalRepublishes() async throws {
    let broadcast = Broadcast<Int>(0)
    // stream() buffers the bootstrap value (0) before any new() call lands.
    let stream = broadcast.stream()

    broadcast.new(0)  // identical to current — must not broadcast
    broadcast.new(1)  // changed — broadcasts
    broadcast.new(1)  // identical — must not broadcast
    broadcast.new(2)  // changed — broadcasts
    broadcast.new(2)  // identical — must not broadcast

    var received: [Int] = []
    for await value in stream.prefix(3) {
      received.append(value)
    }
    #expect(received == [0, 1, 2])
  }

  @Test("update(_:) suppresses transforms that leave an Equatable value unchanged")
  func updateSuppressesNoOpTransforms() async throws {
    let broadcast = Broadcast<Int>(0)
    let stream = broadcast.stream()

    broadcast.update { _ in }  // value unchanged — must not broadcast
    broadcast.update { $0 = 5 }  // changed — broadcasts
    broadcast.update { $0 = 5 }  // re-assigns the same value — must not broadcast
    broadcast.update { $0 += 1 }  // changed — broadcasts

    var received: [Int] = []
    for await value in stream.prefix(3) {
      received.append(value)
    }
    #expect(received == [0, 5, 6])
  }

  @Test("notifyAlways policy delivers writes that leave the value unchanged")
  func notifyAlwaysDeliversNoOpWrites() async throws {
    let broadcast = Broadcast<Int>(0, policy: .notifyAlways)
    let stream = broadcast.stream()

    broadcast.new(0)  // identical to current — still broadcasts
    broadcast.new(0)  // identical — still broadcasts
    broadcast.update { _ in }  // unchanged — still broadcasts

    var received: [Int] = []
    for await value in stream.prefix(4) {
      received.append(value)
    }
    #expect(received == [0, 0, 0, 0])
  }

  @Test("@Broadcasted deduplicates no-op writes for an Equatable value")
  func broadcastedDeduplicatesEquatableWrites() async throws {
    let fixture = BroadcastedFixture()
    let stream = fixture.$value.stream()

    fixture.$value.new(0)  // identical to current — must not broadcast
    fixture.$value.new(1)  // changed — broadcasts
    fixture.$value.new(1)  // identical — must not broadcast
    fixture.$value.new(2)  // changed — broadcasts

    var received: [Int] = []
    for await value in stream.prefix(3) {
      received.append(value)
    }
    #expect(received == [0, 1, 2])
  }

  @Test("@Broadcasted(duplicates: .notifyAlways) delivers every write")
  func broadcastedNotifyAlwaysDeliversEveryWrite() async throws {
    let fixture = NotifyAlwaysFixture()
    let stream = fixture.$value.stream()

    fixture.$value.new(0)  // identical to current — still broadcasts
    fixture.$value.new(0)  // identical — still broadcasts
    fixture.$value.new(1)  // changed — broadcasts

    var received: [Int] = []
    for await value in stream.prefix(4) {
      received.append(value)
    }
    #expect(received == [0, 0, 0, 1])
  }

  @Test("PersistedBroadcast's wrappedValue setter suppresses same-value writes")
  func persistedBroadcastSetterSuppressesIdenticalWrites() async throws {
    let fixture = PersistedBroadcastFixture()
    let stream = fixture.$value.stream()

    fixture.value = 0  // identical to current — must not broadcast
    fixture.value = 1  // changed — broadcasts
    fixture.value = 1  // identical — must not broadcast
    fixture.value = 2  // changed — broadcasts

    var received: [Int] = []
    for await value in stream.prefix(3) {
      received.append(value)
    }
    #expect(received == [0, 1, 2])
  }

  @Test("binding's setter suppresses same-value writes")
  func bindingSetterSuppressesIdenticalWrites() async throws {
    let broadcast = Broadcast<Int>(0)
    let stream = broadcast.stream()
    let binding = broadcast.binding

    binding.wrappedValue = 0  // identical to current — must not broadcast
    binding.wrappedValue = 1  // changed — broadcasts
    binding.wrappedValue = 1  // identical — must not broadcast
    binding.wrappedValue = 2  // changed — broadcasts

    var received: [Int] = []
    for await value in stream.prefix(3) {
      received.append(value)
    }
    #expect(received == [0, 1, 2])
  }

  // Cancelling a consumer runs its stream's termination handler while the
  // runtime holds that consumer's task lock, which delivering a value to the
  // consumer also takes.
  @Test("cancelling stream consumers during a write does not deadlock")
  func cancellingConsumersDuringWriteFinishes() async throws {
    let broadcast = Broadcast<Int>(0)
    for round in 1...10 {
      let received = ThreadSafe(0)
      let consumers = (0..<100)
        .map { _ in
          Task {
            for await _ in broadcast.stream() {
              received { $0 += 1 }
            }
          }
        }
      try await Wait.until(
        { received() == consumers.count },
        { "Expected every consumer to receive the current value in round \(round)" }
      )

      let raced = ThreadSafe(false)
      DispatchQueue.global()
        .async {
          DispatchQueue.concurrentPerform(iterations: 2) { lane in
            if lane == 0 {
              broadcast.new(round)
            } else {
              for consumer in consumers { consumer.cancel() }
            }
          }
          raced(true)
        }
      try await Wait.until(
        { raced() },
        { "Writing while consumers were cancelled deadlocked in round \(round)" }
      )
      for consumer in consumers { await consumer.value }
    }
  }

  @Test("concurrent writes reach a stream in the order they were applied")
  func concurrentWritesArriveInOrder() async throws {
    let broadcast = Broadcast<Int>(0)
    let writes = 1000
    let stream = broadcast.stream()

    DispatchQueue.global()
      .async {
        DispatchQueue.concurrentPerform(iterations: writes) { _ in
          broadcast.update { $0 += 1 }
        }
      }

    var received: [Int] = []
    for await value in stream.prefix(writes + 1) {
      received.append(value)
    }
    #expect(received == Array(0...writes))
  }

  @Test("concurrent writes persist in the order they were applied")
  func concurrentWritesPersistInOrder() async throws {
    let writes = 1000
    let store = OrderRecordingStore()
    let persisted = PersistedBroadcast(wrappedValue: 0, "broadcast-tests-order", store: store)
    let (finished, finish) = AsyncStream<Void>.makeStream()

    DispatchQueue.global()
      .async {
        DispatchQueue.concurrentPerform(iterations: writes) { _ in
          persisted.projectedValue.update { $0 += 1 }
        }
        finish.finish()
      }
    for await _ in finished {}

    #expect(store.storedValues() == Array(1...writes))
    #expect(Int.load(from: store, forKey: "broadcast-tests-order") == persisted.wrappedValue)
  }
}

// Records each value as it is stored, in the order the stores happen.
private final class OrderRecordingStore: KeyValueStore {
  private let backing = FakeKeyValueStore()
  private let stored = ThreadSafe<[Int]>([])

  var allKeys: [String] { backing.allKeys }

  func storedValues() -> [Int] { stored() }

  func data(forKey defaultName: String) -> Data? {
    backing.data(forKey: defaultName)
  }

  func string(forKey defaultName: String) -> String? {
    backing.string(forKey: defaultName)
  }

  func set(_ value: Any?, forKey defaultName: String) {
    stored { stored in
      backing.set(value, forKey: defaultName)
      if let value = Int.load(from: backing, forKey: defaultName) {
        stored.append(value)
      }
    }
  }

  func removeObject(forKey defaultName: String) {
    backing.removeObject(forKey: defaultName)
  }
}

// Verifies the @Broadcasted property wrapper resolves to the
// Equatable-deduplicating init for Equatable values.
private struct BroadcastedFixture {
  @Broadcasted var value: Int = 0
}

// Opts out of dedup via the explicit policy — the path SharedState.onDeck uses.
private struct NotifyAlwaysFixture {
  @Broadcasted(duplicates: .notifyAlways) var value: Int = 0
}

// Exercises `PersistedBroadcast`'s `wrappedValue` setter, which routes through
// `Broadcast.new` from inside a `<T: DefaultsStorable>` generic context.
private struct PersistedBroadcastFixture {
  @PersistedBroadcast("broadcast-tests-dedupe", store: FakeKeyValueStore())
  var value: Int = 0
}
