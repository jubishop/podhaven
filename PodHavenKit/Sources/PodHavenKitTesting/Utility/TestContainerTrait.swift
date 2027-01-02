// Copyright Justin Bishop, 2026

public import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
public import Testing

extension Container {
  fileprivate var testEndActions: Factory<ThreadSafe<[@MainActor @Sendable () -> Void]>> {
    Factory(self) { ThreadSafe([]) }.scope(.cached)
  }
}

// Gives each test its own container, and fails a test whose container outlives it, since whatever
// holds the container, such as a task still running, keeps it and everything it caches alive until
// the test process exits. Each test target declares its own `.container` with this trait, as it
// registers its own fakes.
public struct TestContainerTrait: SuiteTrait, TestTrait, TestScoping {
  private struct FinishedTest: Sendable {
    weak let container: Container?
  }

  public let isRecursive = true
  // Polls, each a `Wait.until` delay apart, for a finished test's container to be released.
  public var releaseAttempts = 1000

  private let prepare: @Sendable () async throws -> Void
  private let endServices: @MainActor @Sendable () -> Void

  // `prepare` runs before the test has a container, and `endServices` ends what the target's
  // services leave running in it.
  public init(
    prepare: @escaping @Sendable () async throws -> Void = {},
    endServices: @escaping @MainActor @Sendable () -> Void = {}
  ) {
    self.prepare = prepare
    self.endServices = endServices
  }

  // Runs `action` when the current test ends, to end what the test started that only its own
  // code can stop, such as a screen it shows, whose view model's tasks run until it disappears.
  public static func atEnd(_ action: @escaping @MainActor @Sendable () -> Void) {
    let actions = Container.shared.testEndActions()
    actions { $0.append(action) }
  }

  // FactoryTesting's own trait does the same, but linking that product gives a test bundle a second
  // copy of FactoryKit, whose containers have none of the registered fakes.
  public static func withNewContainer(_ operation: () async throws -> Void) async throws {
    try await Scope.$singleton.withValue(Scope.singleton.clone()) {
      try await Container.$shared.withValue(Container()) { try await operation() }
    }
  }

  public func provideScope(
    for test: Test,
    testCase: Test.Case?,
    performing function: @concurrent @Sendable () async throws -> Void
  ) async throws {
    // A test can log before it resolves anything, which is when the fakes' registration does this.
    LogCapture.installOnce()
    try await prepare()
    let finishedTest = ThreadSafe<FinishedTest?>(nil)
    try await Self.withNewContainer {
      finishedTest(FinishedTest(container: Container.shared))
      var failure: (any Error)?
      do {
        try await function()
      } catch {
        failure = error
      }
      await endTest()
      if let failure { throw failure }
    }

    guard let finishedTest = finishedTest() else { return }
    do {
      // Work the test's end cancels can start more before it stops, so end it again until the
      // container is released.
      try await Wait.until(
        maxAttempts: releaseAttempts,
        {
          guard let container = finishedTest.container else { return true }
          await Container.$shared.withValue(container) { await endTest() }
          return false
        },
        { "" }
      )
    } catch {
      Issue.record(
        """
        The test's container outlived it. End what the test starts, as TestContainerTrait.atEnd \
        can, and run production tasks that never end on their own through LongLivedTasks.
        """
      )
    }
  }

  @MainActor private func endTest() {
    let pending = Container.shared.testEndActions()
    let actions = pending { actions in
      defer { actions = [] }
      return actions
    }
    for action in actions { action() }
    endServices()
    // The test's long-lived tasks are cancelled and its time ends, so no sleep outlasts it.
    Container.shared.longLivedTasks.reset(.scope)
    (Container.shared.sleeper() as? FakeSleeper)?.end()
  }
}
