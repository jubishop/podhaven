// Copyright Justin Bishop, 2027

import FactoryKit

extension Container {
  var fakeAlert: Factory<FakeAlert> {
    Factory(self) { FakeAlert() }.scope(.cached)
  }
}

// Stands in for the app, which shows the alerts that the package asks for.
@MainActor final class FakeAlert {
  struct Shown {
    let title: String?
    let message: String

    // Only an error leaves its title to the app.
    var isError: Bool { title == nil }
  }

  private(set) var latest: Shown?

  func show(title: String?, message: String) { latest = Shown(title: title, message: message) }

  func dismiss() { latest = nil }
}
