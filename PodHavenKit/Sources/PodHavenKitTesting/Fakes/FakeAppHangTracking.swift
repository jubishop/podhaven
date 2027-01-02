// Copyright Justin Bishop, 2026

public import FactoryKit
public import PodHavenData
import PodHavenKit

extension Container {
  public var fakeAppHangTracking: Factory<FakeAppHangTracking> {
    Factory(self) { FakeAppHangTracking() }.scope(.cached)
  }
}

public final class FakeAppHangTracking: AppHangTracking {
  public enum State: Sendable {
    case reporting
    case paused
  }

  // Sentry reports detected hangs until it is paused.
  private let current = ThreadSafe(State.reporting)

  public var state: State { current() }

  public func pause() { current(.paused) }
  public func resume() { current(.reporting) }
}
