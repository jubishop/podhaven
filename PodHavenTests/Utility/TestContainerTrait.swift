// Copyright Justin Bishop, 2026

import FactoryKit
import FactoryTesting
import Foundation
import Testing
import UIKit

@testable import PodHaven

extension Container {
  fileprivate var testEndActions: Factory<ThreadSafe<[@MainActor @Sendable () -> Void]>> {
    Factory(self) { ThreadSafe([]) }.scope(.cached)
  }
}

// Gives each test its own container, as FactoryTesting's trait does, and fails a test whose
// container outlives it, since whatever holds the container, such as a task still running, keeps
// it and everything it caches alive until the test process exits.
struct TestContainerTrait: SuiteTrait, TestTrait, TestScoping {
  private struct FinishedTest: Sendable {
    weak let container: Container?
  }

  private final class SelectionDelegate: NSObject, UITextSelectionDisplayInteractionDelegate {}

  // The first text selection that UIKit lays out in a process starts a Writing Tools task that
  // never ends, so lay one out before any test has a container for that task to hold. UIKit skips
  // the selection of a field with no size.
  private static let writingToolsStart = Task { @MainActor in
    let field = UITextField(frame: CGRect(x: 0, y: 0, width: 100, height: 40))
    let delegate = SelectionDelegate()
    let selection = UITextSelectionDisplayInteraction(textInput: field, delegate: delegate)
    field.addInteraction(selection)
    selection.layoutManagedSubviews()
  }

  let isRecursive = true
  // Polls, each a `Wait.until` delay apart, for a finished test's container to be released.
  var releaseAttempts = 1000

  // Runs `action` when the current test ends, to end what the test started that only its own
  // code can stop, such as a screen it shows, whose view model's tasks run until it disappears.
  static func atEnd(_ action: @escaping @MainActor @Sendable () -> Void) {
    let actions = Container.shared.testEndActions()
    actions { $0.append(action) }
  }

  func provideScope(
    for test: Test,
    testCase: Test.Case?,
    performing function: @concurrent @Sendable () async throws -> Void
  ) async throws {
    try await Self.writingToolsStart.valueUnlessCancelled()
    let finishedTest = ThreadSafe<FinishedTest?>(nil)
    try await ContainerTrait<Container>.container
      .provideScope(for: test, testCase: testCase) {
        finishedTest(FinishedTest(container: Container.shared))
        var failure: (any Error)?
        do {
          try await function()
        } catch {
          failure = error
        }
        await Self.endTest()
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
          await Container.$shared.withValue(container) { await Self.endTest() }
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

  // Ends what the test leaves running: its own end actions run, the system expires its
  // background tasks, its long-lived tasks are cancelled, and its time ends, so no sleep
  // outlasts it.
  @MainActor private static func endTest() {
    let pending = Container.shared.testEndActions()
    let actions = pending { actions in
      defer { actions = [] }
      return actions
    }
    for action in actions { action() }
    (Container.shared.uiApplication() as? FakeApplication)?.expireAllTasks()
    Container.shared.longLivedTasks.reset(.scope)
    (Container.shared.sleeper() as? FakeSleeper)?.end()
  }
}

// FactoryTesting declares its `.container` on `Trait`, and overload resolution prefers this
// declaration on the more specific `SuiteTrait`, so a suite's `.container` gets this trait.
extension SuiteTrait where Self == TestContainerTrait {
  static var container: Self { Self() }
}
