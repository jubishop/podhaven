// Copyright Justin Bishop, 2026

public import FactoryKit
import Foundation
import Logging
import PodHavenKit
import Sentry
public import SwiftUI

package protocol AppHangTracking: Sendable {
  func pause()
  func resume()
}

private struct SentryAppHangTracking: AppHangTracking {

  @diagnose(
    DeprecatedDeclaration,
    as: ignored,
    reason: "Sentry keeps legacy App Hang tracking until its next major SDK version"
  )
  package func pause() { SentrySDK.pauseAppHangTracking() }

  @diagnose(
    DeprecatedDeclaration,
    as: ignored,
    reason: "Sentry keeps legacy App Hang tracking until its next major SDK version"
  )
  package func resume() { SentrySDK.resumeAppHangTracking() }
}

extension Container {
  package var appHangTracking: Factory<any AppHangTracking> {
    Factory(self) { SentryAppHangTracking() }.scope(.cached)
  }

  public var appHangReportingGate: Factory<AppHangReportingGate> {
    Factory(self) { AppHangReportingGate() }.scope(.cached)
  }
}

// Sentry counts a foreground CarPlay scene as app foreground while the phone
// renders no frames, so reporting follows the phone scene's reported phase,
// never the shared phase's default.
public struct AppHangReportingGate: Sendable {
  @DynamicInjected(\.appHangTracking) private var tracking

  private static let log = Log.as(LogSubsystem.App.appHangReportingGate)

  private let phonePhase = ThreadSafe<ScenePhase?>(nil)

  fileprivate init() {}

  // Sentry reports hangs again each time it starts.
  public func start() {
    guard phonePhase() != .active else { return }
    tracking.pause()
    Self.log.debug("Paused app-hang reporting until the phone scene is active")
  }

  public func handleScenePhaseChange(to phase: ScenePhase) {
    phonePhase(phase)
    guard phase == .active else {
      tracking.pause()
      Self.log.debug("Paused app-hang reporting: phone scene is \(phase)")
      return
    }

    tracking.resume()
    Self.log.debug("Resumed app-hang reporting: phone scene is active")
  }
}
