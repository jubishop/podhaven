// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import Logging
import PodHavenData
import PodHavenKit
import UIKit

extension Container {
  // Answers the package's requests for background tasks. Resolves nothing, so the app calls this
  // before any launch step can download.
  func registerBackgroundTasks() {
    startBackgroundTask.register {
      { name, onExpiration in BackgroundTask.start(withName: name, onExpiration: onExpiration) }
    }
  }
}

@MainActor final class BackgroundTask: BackgroundTasking {
  private static var application: any ApplicationProviding { Container.shared.uiApplication() }
  private static var launchTimeline: LaunchTimeline { Container.shared.launchTimeline() }

  // Roughly the most time left when iOS calls expiration handlers.
  private static let expirationWarningTime: TimeInterval = 5

  // `backgroundTimeRemaining` is an estimate that can rise slightly without a new grant.
  private static let estimateError: TimeInterval = 1

  private static let log = Log.as(LogSubsystem.App.backgroundTask)

  let name: String
  var id: UIBackgroundTaskIdentifier = .invalid
  var isHeld: Bool { id != .invalid }

  // MARK: - Start

  private init(withName name: String) {
    self.name = name
  }

  // iOS calls expiration handlers once, shortly before it kills an app that still holds a task, and
  // never calls the handler of a task begun after that, until it grants the app more time. The time
  // left tells only once a task has begun: it can read zero until then, though iOS grants more.
  private static var isBackgroundTimeSpent: Bool {
    application.backgroundTimeRemaining < expirationWarningTime + estimateError
  }

  // Holds nothing, leaving `id` invalid, once the app's background time is spent.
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
    guard backgroundTask.id != .invalid else { return backgroundTask }
    guard !isBackgroundTimeSpent else {
      Self.log.info("start: \(name) ended at once, since the app's background time is spent")
      application.endBackgroundTask(backgroundTask.id)
      backgroundTask.id = .invalid
      return backgroundTask
    }
    launchTimeline.record(.began, of: name, kind: .uiApplication)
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
