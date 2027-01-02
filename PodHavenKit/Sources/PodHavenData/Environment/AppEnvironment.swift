// Copyright Justin Bishop, 2025

import FactoryKit
public import Foundation
import Logging
public import PodHavenKit

public enum AppDistribution: Sendable {
  case appStore
  case testFlight
  case marketplace(String)
  case web
  case other
  case unknown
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

public enum EnvironmentType: String, Sendable {
  case appStore
  case iPhoneDev
  case macDev
  case simulator
  case testFlight
  case testing
  case deployed

  // `.deployed` is a release build whose distribution channel hasn't been
  // refined to `.appStore` / `.testFlight` yet.
  public var isRelease: Bool {
    switch self {
    case .deployed, .appStore, .testFlight: true
    case .iPhoneDev, .macDev, .simulator, .testing: false
    }
  }

  public var allowsDiagnostics: Bool {
    switch self {
    case .appStore, .deployed: false
    case .iPhoneDev, .macDev, .simulator, .testFlight, .testing: true
    }
  }
}

// Where this copy of the app runs, and how it was distributed.
extension AppInfo {
  private static let log = Log.as(LogSubsystem.App.appInfo)
  private static var state: AppInfoState { Container.shared.appInfoState() }

  // Nil when iOS had none at launch, as between a restart and the first unlock.
  public static var deviceIdentifier: String? { state.deviceIdentifier() }
  public static var myDevice: Bool { deviceIdentifier == "6B915F57-D7FC-4249-8FAD-B71F5D362CEB" }

  public static var environment: EnvironmentType {
    set { state.environment.new(newValue) }
    get { state.environment.current }
  }

  public static func initializeEnvironment(deviceIdentifier: UUID?) {
    state.initializeOnce.run {
      state.deviceIdentifier(deviceIdentifier?.uuidString)
      environment = detectEnvironment()
    }
  }

  public static func finalizeEnvironment() async {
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
}
