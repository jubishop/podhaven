// Copyright Justin Bishop, 2026

import FactoryKit
import Logging
import PodHavenData
import PodHavenKit
import UIKit

extension Container {
  @MainActor var memoryWarningMonitor: Factory<MemoryWarningMonitor> {
    Factory(self) { MemoryWarningMonitor() }.scope(.cached)
  }
}

@MainActor final class MemoryWarningMonitor {
  private static let log = Log.as(LogSubsystem.App.memoryWarningMonitor)
  private var task: Task<Void, Never>?

  fileprivate init() {}

  deinit { task?.cancel() }

  func start() {
    guard task == nil else { return }
    let warnings =
      Container.shared.notifications()(UIApplication.didReceiveMemoryWarningNotification)
    let alert = Container.shared.alert()
    let longLivedTasks = Container.shared.longLivedTasks()
    task = longLivedTasks.run(priority: Container.shared.taskPriority()(.utility)) { @MainActor in
      for await _ in warnings {
        guard !Task.isCancelled else { return }
        Self.log.notice("System memory warning received")
        if AppInfo.environment.allowsDiagnostics, AppInfo.myDevice {
          alert("Memory warning received")
        }
        do {
          try await Container.shared.appDB().releaseMemory()
        } catch {
          Self.log.caughtError("Database memory release failed", error)
        }
      }
    }
  }
}
