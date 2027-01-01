// Copyright Justin Bishop, 2026

import FactoryKit
import PodHavenKit

@testable import PodHaven

extension Container {
  var fakeAppHangTracking: Factory<FakeAppHangTracking> {
    Factory(self) { FakeAppHangTracking() }.scope(.cached)
  }
}

final class FakeAppHangTracking: AppHangTracking {
  enum State: Sendable {
    case reporting
    case paused
  }

  // Sentry reports detected hangs until it is paused.
  private let current = ThreadSafe(State.reporting)

  var state: State { current() }

  func pause() { current(.paused) }
  func resume() { current(.reporting) }
}
