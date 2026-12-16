// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import Logging
import UIKit

@MainActor final class BackgroundTask {
  private static var application: any ApplicationProviding { Container.shared.uiApplication() }
  private static var launchTimeline: LaunchTimeline { Container.shared.launchTimeline() }

  private static let log = Log.as(LogSubsystem.App.backgroundTask)

  let name: String
  var id: UIBackgroundTaskIdentifier = .invalid

  // MARK: - Start

  private init(withName name: String) {
    self.name = name
  }

  static func start(
    withName name: String = #function,
    onExpiration: (@MainActor @Sendable () -> Void)? = nil
  ) -> BackgroundTask {
    Self.log.debug("start: \(name)")
    let backgroundTask = BackgroundTask(withName: name)
    backgroundTask.id = application.beginBackgroundTask(withName: name) {
      Self.launchTimeline.record(.expired, of: name, kind: .uiApplication)
      guard backgroundTask.id != .invalid else {
        Self.log.warning("start: \(name) id invalid in expirationHandler?")
        return
      }
      Self.log.info("start: \(name) expirationHandler")
      onExpiration?()
      backgroundTask.release()
    }
    if backgroundTask.id != .invalid {
      launchTimeline.record(.began, of: name, kind: .uiApplication)
    }
    return backgroundTask
  }

  // MARK: - End

  func end() {
    guard id != .invalid else {
      Self.log.info("end: \(name) id invalid in end")
      return
    }
    Self.log.debug("end: \(name)")
    release()
  }

  private func release() {
    Self.application.endBackgroundTask(id)
    id = .invalid
    Self.launchTimeline.record(.ended, of: name, kind: .uiApplication)
  }

  deinit {
    Assert.precondition(
      id == .invalid,
      "BackgroundTask: \(name) deinitialized without end()?"
    )
  }
}
