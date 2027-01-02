// Copyright Justin Bishop, 2025

public protocol Sleepable: Sendable {
  func sleep(for duration: Duration) async throws
}
