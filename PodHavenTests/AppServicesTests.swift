// Copyright Justin Bishop, 2027

import FactoryKit
import PodHavenData
import PodHavenKitTesting
import Testing
import UIKit

@testable import PodHaven

// RefreshNotificationTests covers the app's answers on notifications, and BackgroundTaskTests those
// on background tasks.
@Suite("of what the app does for the package", .container)
@MainActor struct AppServicesTests {
  @Test(
    "the package sees the app as active only in the foreground with no interruption",
    arguments: [UIApplication.State.active, .inactive, .background]
  )
  func packageSeesApplicationState(state: UIApplication.State) {
    Container.shared.fakeApplication().applicationState = state

    #expect(Container.shared.isApplicationActive()() == (state == .active))
  }

  @Test("preparing for a background refresh starts the state and cache managers once")
  func preparationStartsManagersOnce() async {
    let prepare = Container.shared.prepareForBackgroundRefresh()

    let operations = await LogCapture.withSink { sink in
      await prepare()
      await prepare()
      return sink.captured()
        .filter { $0.metadata["operationState"] == "completed" }
        .compactMap { $0.metadata["operationKind"] }
    }

    #expect(operations == ["startup.stateManager", "startup.cacheManager"])
  }
}
