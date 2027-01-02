// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import UIKit

#if !DEBUG
import MarketplaceKit
#endif

@MainActor protocol DeviceIdentifying {
  var identifierForVendor: UUID? { get }
}

extension UIDevice: DeviceIdentifying {}

extension Container {
  @MainActor var uiDevice: Factory<any DeviceIdentifying> {
    Factory(self) { UIDevice.current }.scope(.cached)
  }
}

extension AppDistribution {
  @concurrent static func current() async throws -> AppDistribution {
    #if DEBUG
    return .other
    #else
    switch try await AppDistributor.current {
    case .appStore: return .appStore
    case .testFlight: return .testFlight
    case .marketplace(let identifier): return .marketplace(identifier)
    case .web: return .web
    case .other: return .other
    @unknown default: return .unknown
    }
    #endif
  }
}

extension AppInfo {
  static func openSettings() {
    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
    Task { @MainActor in Container.shared.uiApplication().open(url) }
  }

  @MainActor static func initializeEnvironment() {
    initializeEnvironment(deviceIdentifier: Container.shared.uiDevice().identifierForVendor)
  }
}
