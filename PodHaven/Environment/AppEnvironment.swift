// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import Logging
import PodHavenKit
import UIKit

#if !DEBUG
import MarketplaceKit
#endif

@MainActor protocol DeviceIdentifying {
  var identifierForVendor: UUID? { get }
}

extension UIDevice: DeviceIdentifying {}

enum AppDistribution: Sendable {
  case appStore
  case testFlight
  case marketplace(String)
  case web
  case other
  case unknown
}

extension Container {
  @MainActor var uiDevice: Factory<any DeviceIdentifying> {
    Factory(self) { UIDevice.current }.scope(.cached)
  }

  // In the Simulator the iOS share sheet can't reach the Mac, so debug exports
  // write straight to the host Desktop via the path the Simulator injects.
  var simulatorHostDesktop: Factory<URL?> {
    Factory(self) {
      guard let hostHome = ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"]
      else { return nil }
      return URL(filePath: hostHome).appending(path: "Desktop")
    }
  }

  var appDistributor: Factory<@concurrent () async throws -> AppDistribution> {
    Factory(self) {
      {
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
    .scope(.cached)
  }
}

private struct AppInfoState: Sendable {
  let initializeOnce = Once()
  let finalizeOnce = AsyncOnce()
  let deviceIdentifier = ThreadSafe<String?>(nil)
  let environment = Broadcast(AppInfo.detectEnvironment())

  fileprivate init() {}
}

extension Container {
  fileprivate var appInfoState: Factory<AppInfoState> {
    Factory(self) { AppInfoState() }.scope(.cached)
  }
}

enum EnvironmentType: String {
  case appStore
  case iPhoneDev
  case macDev
  case simulator
  case testFlight
  case testing
  case deployed

  // `.deployed` is a release build whose distribution channel hasn't been
  // refined to `.appStore` / `.testFlight` yet.
  var isRelease: Bool {
    switch self {
    case .deployed, .appStore, .testFlight: true
    case .iPhoneDev, .macDev, .simulator, .testing: false
    }
  }

  var allowsDiagnostics: Bool {
    switch self {
    case .appStore, .deployed: false
    case .iPhoneDev, .macDev, .simulator, .testFlight, .testing: true
    }
  }
}

// What only the app knows of itself, such as how it was distributed.
extension AppInfo {
  private static let log = Log.as(LogSubsystem.App.appInfo)
  private static var state: AppInfoState { Container.shared.appInfoState() }

  // MARK: - System Settings

  static func openSettings() {
    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
    Task { @MainActor in Container.shared.uiApplication().open(url) }
  }

  // MARK: - Environment Info

  // Nil when iOS had none at launch, as between a restart and the first unlock.
  static var deviceIdentifier: String? { state.deviceIdentifier() }
  static var myDevice: Bool { deviceIdentifier == "6B915F57-D7FC-4249-8FAD-B71F5D362CEB" }

  static var environment: EnvironmentType {
    set { state.environment.new(newValue) }
    get { state.environment.current }
  }

  @MainActor static func initializeEnvironment() {
    state.initializeOnce.run {
      state.deviceIdentifier(Container.shared.uiDevice().identifierForVendor?.uuidString)
      environment = detectEnvironment()
    }
  }

  static func finalizeEnvironment() async {
    await state.finalizeOnce.run {
      guard environment == .deployed else { return }
      do {
        let refined: EnvironmentType
        switch try await Container.shared.appDistributor()() {
        case .appStore:
          refined = .appStore
        case .testFlight:
          refined = .testFlight
        case .marketplace(let identifier):
          log.notice(
            "Distributed via marketplace \(identifier); treating as App Store for debug gating"
          )
          refined = .appStore
        case .web:
          log.notice("AppDistributor.web; treating as App Store for debug gating")
          refined = .appStore
        case .other:
          log.notice("AppDistributor.other; treating as App Store for debug gating")
          refined = .appStore
        case .unknown:
          log.warning("Unknown AppDistributor; treating as App Store for debug gating")
          refined = .appStore
        }
        log.debug("Environment refined to \(refined)")
        environment = refined
      } catch {
        log.caughtError(
          "finalizeEnvironment: AppDistributor.current failed; defaulting to .appStore",
          error
        )
        environment = .appStore
      }
    }
  }

  fileprivate static func detectEnvironment() -> EnvironmentType {
    guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    else { return .testing }

    #if targetEnvironment(simulator)
    return .simulator
    #else
    #if DEBUG
    return currentDevelopmentEnvironment()
    #else
    // Refined async by `finalizeEnvironment()` once `AppDistributor.current` resolves.
    return .deployed
    #endif
    #endif
  }

  private static func currentDevelopmentEnvironment() -> EnvironmentType {
    (ProcessInfo.processInfo.isMacCatalystApp || ProcessInfo.processInfo.isiOSAppOnMac)
      ? .macDev : .iPhoneDev
  }

  static var countryCode: String {
    Locale.current.region?.identifier.lowercased() ?? "us"
  }

  static var languageCode: String? {
    Locale.current.language.languageCode?.identifier
  }
}
