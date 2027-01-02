// Copyright Justin Bishop, 2027

public import FactoryKit
import PodHavenKit

// Time the system gives the app to finish some work before suspending it.
@MainActor public protocol BackgroundTasking: Sendable {
  // False when the system grants no time, and once the task ends or expires.
  var isHeld: Bool { get }

  func end()
}

public typealias StartBackgroundTask =
  @MainActor @Sendable (
    _ name: String,
    _ onExpiration: (@MainActor @Sendable () -> Void)?
  ) -> any BackgroundTasking

extension Container {
  // Only an app has background tasks, so the app registers this as it starts, before it can open
  // its database, or start or finish a download.
  public var startBackgroundTask: Factory<StartBackgroundTask> {
    Factory(self) { Assert.fatal("The app has registered no way to start a background task") }
  }
}
