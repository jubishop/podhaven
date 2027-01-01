// Copyright Justin Bishop, 2026

public import FactoryKit
import Foundation

extension Container {
  public var standardDefaults: Factory<any KeyValueStore> {
    Factory(self) { UserDefaults.standard }
  }

  public var sharedDefaults: Factory<any KeyValueStore> {
    Factory(self) {
      guard let defaults = UserDefaults(suiteName: AppInfo.appGroupID) else {
        Assert.fatal("UserDefaults not found for \(AppInfo.appGroupID)")
      }
      return defaults
    }
    .scope(.cached)
  }
}
