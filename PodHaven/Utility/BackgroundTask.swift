// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import Logging
import UIKit

extension Container {
  fileprivate var backgroundTimeAtExpiration: Factory<ThreadSafe<TimeInterval?>> {
    Factory(self) { ThreadSafe(nil) }.scope(.cached)
  }
}

@MainActor final class BackgroundTask {
  private static var application: any ApplicationProviding { Container.shared.uiApplication() }
  private static var backgroundTimeAtExpiration: ThreadSafe<TimeInterval?> {
    Container.shared.backgroundTimeAtExpiration()
  }
  private static var launchTimeline: LaunchTimeline { Container.shared.launchTimeline() }

  // Roughly the most time left when iOS calls expiration handlers.
  private static let expirationWarningTime: TimeInterval = 5

  // `backgroundTimeRemaining` is an estimate that can rise slightly without a new grant.
  private static let estimateError: TimeInterval = 1

  private static let log = Log.as(LogSubsystem.App.backgroundTask)

  let name: String
  var id: UIBackgroundTaskIdentifier = .invalid

  // MARK: - Start

  private init(withName name: String) {
    self.name = name
  }

  // iOS calls expiration handlers once, shortly before it kills an app that still holds a task, and
  // never calls the handler of a task begun after that, until it grants the app more time. When no
  // task was held then, only the time left shows it.
  private static var isBackgroundTimeSpent: Bool {
    let remaining = application.backgroundTimeRemaining
    return backgroundTimeAtExpiration { atExpiration in
      let spentTime = max(atExpiration ?? 0, expirationWarningTime) + estimateError
      guard remaining >= spentTime else { return true }
      atExpiration = nil
      return false
    }
  }

  private static func recordExpiration() {
    let remaining = application.backgroundTimeRemaining
    backgroundTimeAtExpiration(remaining < .greatestFiniteMagnitude ? remaining : nil)
  }

  // Holds nothing, leaving `id` invalid, once the app's background time is spent.
  static func start(
    withName name: String = #function,
    onExpiration: (@MainActor @Sendable () -> Void)? = nil
  ) -> BackgroundTask {
    Self.log.debug("start: \(name)")
    let backgroundTask = BackgroundTask(withName: name)
    guard !isBackgroundTimeSpent else {
      Self.log.info("start: \(name) not begun, since the app's background time is spent")
      return backgroundTask
    }
    backgroundTask.id = application.beginBackgroundTask(withName: name) {
      Self.launchTimeline.record(.expired, of: name, kind: .uiApplication)
      Self.recordExpiration()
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
