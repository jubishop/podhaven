// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of LongLivedTasks tests", .container)
struct LongLivedTasksTests {
  @Test("releasing the long-lived tasks cancels the tasks they run")
  func releasingCancelsTasks() async throws {
    let neverOpened = AsyncLatch<Void>()
    let cancelled = AsyncLatch<Void>()
    Container.shared.longLivedTasks()
      .run {
        do {
          try await neverOpened.wait()
        } catch {
          cancelled.open()
        }
      }

    Container.shared.longLivedTasks.reset(.scope)

    try await cancelled.wait()
  }

  @Test("a task that finished before the long-lived tasks are released isn't held until then")
  func finishedTasksAreNotHeld() async {
    let task = Container.shared.longLivedTasks().run {}
    await task.value

    Container.shared.longLivedTasks.reset(.scope)

    #expect(!task.isCancelled)
  }
}
