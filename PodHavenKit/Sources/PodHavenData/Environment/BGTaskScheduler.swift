// Copyright Justin Bishop, 2026

public import FactoryKit
import PodHavenKit

extension Container {
  public var bgTaskScheduler: Factory<any BGTaskScheduling> {
    Factory(self) {
      #if os(iOS)
      SystemBGTaskScheduler()
      #else
      Assert.fatal("Only iOS schedules background tasks")
      #endif
    }
  }
}
