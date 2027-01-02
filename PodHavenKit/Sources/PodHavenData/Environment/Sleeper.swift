// Copyright Justin Bishop, 2025

public import FactoryKit
import Foundation

extension Container {
  public var sleeper: Factory<any Sleepable> {
    Factory(self) { Sleeper() }.cached
  }
}

struct Sleeper: Sleepable {
  func sleep(for duration: Duration) async throws {
    try await Task.sleep(for: duration)
  }
}
