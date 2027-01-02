// Copyright Justin Bishop, 2026

import Foundation
public import PodHavenData
import PodHavenKit

// Parks the calls that reach `park()`: every call after `hold()`, or only the
// next one after `holdNext()`, which can wait for one episode's call and let
// others pass, such as the cache manager's. `release()` resumes them all and
// ends a `hold()`, but leaves armed a `holdNext()` that no call has reached, so
// arming one first parks the next call after the release.
public final class CallHold: Sendable {
  private enum Mode {
    case open
    case next(Episode.ID?)
    case all

    func holds(_ episodeID: Episode.ID?) -> Bool {
      switch self {
      case .open: false
      case .next(let held): held == nil || held == episodeID
      case .all: true
      }
    }
  }

  private struct State {
    var mode = Mode.open
    var parked: [CheckedContinuation<Void, Never>] = []
  }

  private let state = ThreadSafe(State())
  // Written under `state` so counts arrive in order; no stream termination
  // handler takes that lock.
  private let parkedCounts = Broadcast(0)

  public init() {}

  public var parkedCount: Int { state { $0.parked.count } }

  public func hold() {
    state { $0.mode = .all }
  }

  public func holdNext(for episodeID: Episode.ID? = nil) {
    state { $0.mode = .next(episodeID) }
  }

  public func park(for episodeID: Episode.ID? = nil) async {
    guard state({ $0.mode.holds(episodeID) }) else { return }
    await withCheckedContinuation { continuation in
      let parked = state { state in
        guard state.mode.holds(episodeID) else { return false }
        if case .next = state.mode { state.mode = .open }
        state.parked.append(continuation)
        parkedCounts.new(state.parked.count)
        return true
      }
      if !parked { continuation.resume() }
    }
  }

  public func release() {
    let parked = state { state in
      if case .all = state.mode { state.mode = .open }
      let parked = state.parked
      state.parked = []
      parkedCounts.new(0)
      return parked
    }
    for continuation in parked { continuation.resume() }
  }

  // Resumes the call that parked first, as the writer runs its oldest queued
  // transaction, and keeps holding the rest.
  public func releaseFirst() {
    let first = state { state -> CheckedContinuation<Void, Never>? in
      guard !state.parked.isEmpty else { return nil }
      let first = state.parked.removeFirst()
      parkedCounts.new(state.parked.count)
      return first
    }
    first?.resume()
  }

  public func waitForParked(count: Int = 1) async throws {
    try await Wait.until(
      { self.parkedCount >= count },
      { "Expected at least \(count) parked calls, got \(self.parkedCount)" }
    )
  }

  public func awaitParked(count: Int = 1) async throws {
    for await parked in parkedCounts.stream() where parked >= count {
      return
    }
    throw WaitError.conditionUnmet(
      "Expected at least \(count) parked calls, got \(parkedCount)"
    )
  }
}
