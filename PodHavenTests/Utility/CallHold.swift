// Copyright Justin Bishop, 2026

import Foundation

@testable import PodHaven

// Parks the calls that reach `park()`: every call after `hold()`, or only the
// next one after `holdNext()`. `release()` resumes them all and ends a
// `hold()`, but leaves armed a `holdNext()` that no call has reached, so arming
// one first parks the next call after the release.
final class CallHold: Sendable {
  private enum Mode {
    case open
    case next
    case all
  }

  private struct State {
    var mode = Mode.open
    var parked: [CheckedContinuation<Void, Never>] = []
  }

  private let state = ThreadSafe(State())
  // Written under `state` so counts arrive in order; no stream termination
  // handler takes that lock.
  private let parkedCounts = Broadcast(0)

  var parkedCount: Int { state { $0.parked.count } }

  func hold() {
    state { $0.mode = .all }
  }

  func holdNext() {
    state { $0.mode = .next }
  }

  func park() async {
    guard state({ $0.mode != .open }) else { return }
    await withCheckedContinuation { continuation in
      let parked = state { state in
        switch state.mode {
        case .open: return false
        case .next: state.mode = .open
        case .all: break
        }
        state.parked.append(continuation)
        parkedCounts.new(state.parked.count)
        return true
      }
      if !parked { continuation.resume() }
    }
  }

  func release() {
    let parked = state { state in
      if state.mode == .all { state.mode = .open }
      let parked = state.parked
      state.parked = []
      parkedCounts.new(0)
      return parked
    }
    for continuation in parked { continuation.resume() }
  }

  // Resumes the call that parked first, as the writer runs its oldest queued
  // transaction, and keeps holding the rest.
  func releaseFirst() {
    let first = state { state -> CheckedContinuation<Void, Never>? in
      guard !state.parked.isEmpty else { return nil }
      let first = state.parked.removeFirst()
      parkedCounts.new(state.parked.count)
      return first
    }
    first?.resume()
  }

  func waitForParked(count: Int = 1) async throws {
    try await Wait.until(
      { self.parkedCount >= count },
      { "Expected at least \(count) parked calls, got \(self.parkedCount)" }
    )
  }

  func awaitParked(count: Int = 1) async throws {
    for await parked in parkedCounts.stream() where parked >= count {
      return
    }
    throw TestError.waitUntilFailure(
      "Expected at least \(count) parked calls, got \(parkedCount)"
    )
  }
}
