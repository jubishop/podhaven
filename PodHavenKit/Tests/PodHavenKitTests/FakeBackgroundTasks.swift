// Copyright Justin Bishop, 2027

import FactoryKit
import PodHavenData
import PodHavenKit
import PodHavenKitTesting

extension Container {
  var fakeBackgroundTasks: Factory<FakeBackgroundTasks> {
    Factory(self) { FakeBackgroundTasks() }.scope(.cached)
  }
}

// Stands in for the app, which starts the background tasks that the package asks for.
@MainActor final class FakeBackgroundTasks: FakeCallable {
  @MainActor final class BackgroundTask: BackgroundTasking {
    let name: String
    private(set) var isHeld: Bool
    private(set) var endCount = 0

    private let ended = AsyncLatch<Void>()
    private var onExpiration: (@MainActor @Sendable () -> Void)?
    private let onEnd: @MainActor @Sendable () -> Void

    fileprivate init(
      name: String,
      isHeld: Bool,
      onExpiration: (@MainActor @Sendable () -> Void)?,
      onEnd: @escaping @MainActor @Sendable () -> Void
    ) {
      self.name = name
      self.isHeld = isHeld
      self.onExpiration = onExpiration
      self.onEnd = onEnd
    }

    func end() {
      guard isHeld else { return }
      isHeld = false
      onExpiration = nil
      endCount += 1
      onEnd()
      ended.open()
    }

    func awaitEnd() async throws { try await ended.wait() }

    fileprivate func expire() {
      guard isHeld else { return }
      onExpiration.take()?()
      isHeld = false
    }
  }

  nonisolated let callOrder = ThreadSafe<Int>(0)
  nonisolated let callsByType = ThreadSafe<[ObjectIdentifier: [any MethodCalling]]>([:])

  // Whether the system has time to give the next task.
  var grantsTime = true

  private var started: [BackgroundTask] = []
  private var firstStarts: [String: AsyncLatch<BackgroundTask>] = [:]

  var heldTasks: [BackgroundTask] { started.filter(\.isHeld) }

  func start(
    _ name: String,
    onExpiration: (@MainActor @Sendable () -> Void)?
  ) -> any BackgroundTasking {
    recordCall(methodName: "start", parameters: name)
    let task = BackgroundTask(name: name, isHeld: grantsTime, onExpiration: onExpiration) {
      [weak self] in self?.recordCall(methodName: "end", parameters: name)
    }
    started.append(task)
    firstStart(named: name).open(task)
    return task
  }

  func tasks(named name: String) -> [BackgroundTask] {
    started.filter { $0.name == name }
  }

  func awaitFirstTask(named name: String) async throws -> BackgroundTask {
    try await firstStart(named: name).wait()
  }

  func expireAll() {
    for task in started { task.expire() }
  }

  private func firstStart(named name: String) -> AsyncLatch<BackgroundTask> {
    if let latch = firstStarts[name] { return latch }
    let latch = AsyncLatch<BackgroundTask>()
    firstStarts[name] = latch
    return latch
  }
}
