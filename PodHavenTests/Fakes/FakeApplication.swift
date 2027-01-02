// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import UIKit

@testable import PodHaven

extension Container {
  var fakeApplication: Factory<FakeApplication> {
    Factory(self) { FakeApplication() }.scope(.cached)
  }
}

final class FakeApplication: ApplicationProviding, FakeCallable {
  nonisolated let callOrder = ThreadSafe<Int>(0)
  nonisolated let callsByType = ThreadSafe<[ObjectIdentifier: [any MethodCalling]]>([:])

  // MARK: - State

  var applicationState: UIApplication.State = .active
  var isProtectedDataAvailable = true
  var hasCarPlayScene = false
  var backgroundTimeRemaining = TimeInterval.greatestFiniteMagnitude
  var backgroundTimeGrantedToNextTask: TimeInterval?

  private var nextTaskIdentifier: Int = 1
  private var activeTasks: [UIBackgroundTaskIdentifier: (@MainActor @Sendable () -> Void)?] = [:]
  private var begunTasks: [(identifier: UIBackgroundTaskIdentifier, name: String?)] = []
  private var firstBeginLatches: [String: AsyncLatch<UIBackgroundTaskIdentifier>] = [:]
  private var endLatches: [UIBackgroundTaskIdentifier: AsyncLatch<Void>] = [:]

  var openedURLs: [URL] = []
  var onEndEditing: (@MainActor () -> Void)?

  // MARK: - Background Tasks

  func beginBackgroundTask(
    withName taskName: String?,
    expirationHandler handler: (@MainActor @Sendable () -> Void)?
  ) -> UIBackgroundTaskIdentifier {
    recordCall(methodName: "beginBackgroundTask", parameters: taskName)

    let identifier = UIBackgroundTaskIdentifier(rawValue: nextTaskIdentifier)
    nextTaskIdentifier += 1
    activeTasks[identifier] = handler
    begunTasks.append((identifier, taskName))
    if let grantedTime = backgroundTimeGrantedToNextTask.take() {
      backgroundTimeRemaining = grantedTime
    }
    if let taskName { firstBeginLatch(named: taskName).open(identifier) }
    return identifier
  }

  func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier) {
    recordCall(methodName: "endBackgroundTask", parameters: identifier.rawValue)

    activeTasks.removeValue(forKey: identifier)
    endLatch(for: identifier).open()
  }

  // MARK: - URL Opening

  func open(
    _ url: URL,
    options: [UIApplication.OpenExternalURLOptionsKey: Any],
    completionHandler completion: (@MainActor @Sendable (Bool) -> Void)?
  ) {
    recordCall(methodName: "open", parameters: url)

    openedURLs.append(url)
    completion?(true)
  }

  // MARK: - Text Editing

  func endEditing() {
    recordCall(methodName: "endEditing")

    onEndEditing?()
  }

  // MARK: - Test Helpers

  var activeTaskCount: Int {
    activeTasks.count
  }

  func hasActiveTask(identifier: UIBackgroundTaskIdentifier) -> Bool {
    activeTasks[identifier] != nil
  }

  func taskIdentifiers(named name: String) -> [UIBackgroundTaskIdentifier] {
    begunTasks.filter { $0.name == name }.map(\.identifier)
  }

  func endCallCount(for identifier: UIBackgroundTaskIdentifier) -> Int {
    calls(of: MethodCall<Int>.self)
      .count { call in
        call.methodName == "endBackgroundTask" && call.parameters == identifier.rawValue
      }
  }

  func awaitFirstTask(named name: String) async throws -> UIBackgroundTaskIdentifier {
    try await firstBeginLatch(named: name).wait()
  }

  func awaitEnd(of identifier: UIBackgroundTaskIdentifier) async throws {
    try await endLatch(for: identifier).wait()
  }

  func expireAllTasks() {
    for (identifier, handler) in activeTasks {
      handler?()
      activeTasks.removeValue(forKey: identifier)
    }
  }

  func expireTask(_ identifier: UIBackgroundTaskIdentifier) {
    guard let handler = activeTasks[identifier] else { return }
    handler?()
    activeTasks.removeValue(forKey: identifier)
  }

  private func firstBeginLatch(named name: String) -> AsyncLatch<UIBackgroundTaskIdentifier> {
    if let latch = firstBeginLatches[name] { return latch }
    let latch = AsyncLatch<UIBackgroundTaskIdentifier>()
    firstBeginLatches[name] = latch
    return latch
  }

  private func endLatch(for identifier: UIBackgroundTaskIdentifier) -> AsyncLatch<Void> {
    if let latch = endLatches[identifier] { return latch }
    let latch = AsyncLatch<Void>()
    endLatches[identifier] = latch
    return latch
  }
}
