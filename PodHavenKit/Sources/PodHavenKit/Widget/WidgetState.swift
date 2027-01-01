// Copyright Justin Bishop, 2026

public import FactoryKit
import Foundation

extension Container {
  public var widgetState: Factory<WidgetState> {
    Factory(self) { WidgetState() }.scope(.cached)
  }
}

public struct WidgetState: Sendable {
  @PersistedThreadSafe("skipForwardInterval", store: Container.shared.sharedDefaults())
  public var skipForwardInterval: Int = 30

  @PersistedThreadSafe("skipBackwardInterval", store: Container.shared.sharedDefaults())
  public var skipBackwardInterval: Int = 15

  @PersistedThreadSafe("playbackStatus", store: Container.shared.sharedDefaults())
  public var playbackStatus: PlaybackStatus = .stopped

  @PersistedThreadSafe("lastWidgetUpgradeRecoveryBuild", store: Container.shared.sharedDefaults())
  public var lastUpgradeRecoveryBuild: String? = nil

  fileprivate init() {}
}
