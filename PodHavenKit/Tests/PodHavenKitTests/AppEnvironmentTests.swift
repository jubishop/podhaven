// Copyright Justin Bishop, 2027

import FactoryKit
import Foundation
import Observation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@Suite("of AppEnvironment tests", .container)
@MainActor struct AppEnvironmentTests {
  @Test(
    "non-TestFlight distribution channels keep diagnostics disabled",
    arguments: [AppDistribution.appStore, .marketplace("example"), .web, .other, .unknown]
  )
  func otherDistributionChannels(_ distribution: AppDistribution) async throws {
    AppInfo.environment = .deployed
    Container.shared.appDistributor.register { { distribution } }
    await AppInfo.finalizeEnvironment()
    #expect(AppInfo.environment == .appStore)
    #expect(!AppInfo.environment.allowsDiagnostics)
    #expect(AppInfo.environment.isRelease)
  }

  @Test("Settings eligibility is observable when distribution detection completes")
  func settingsObservesDistributionChanges() {
    AppInfo.environment = .deployed
    let changed = Broadcast(false)
    withObservationTracking {
      #expect(!AppInfo.environment.allowsDiagnostics)
      #expect(AppInfo.environment.isRelease)
    } onChange: {
      changed.new(true)
    }

    AppInfo.environment = .testFlight
    #expect(changed.value)
    #expect(AppInfo.environment.allowsDiagnostics)
    #expect(AppInfo.environment.isRelease)
  }
}
