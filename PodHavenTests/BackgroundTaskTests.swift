// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing
import UIKit

@testable import PodHaven

@Suite("of BackgroundTask tests", .container)
@MainActor struct BackgroundTaskTests {
  @DynamicInjected(\.uiApplication) private var uiApplication
  @DynamicInjected(\.fakeApplication) var fakeApplication

  // MARK: - Start Tests

  @Test("that starting a background task calls beginBackgroundTask")
  func testStartCallsBeginBackgroundTask() async throws {
    let backgroundTask = BackgroundTask.start(withName: "TestTask")

    let call = try fakeApplication.expectCall(
      methodName: "beginBackgroundTask",
      parameters: String?.self
    )
    #expect(call.parameters == "TestTask")
    #expect(backgroundTask.id != .invalid)
    #expect(fakeApplication.activeTaskCount == 1)

    backgroundTask.end()
  }

  @Test("that starting a background task returns a valid task identifier")
  func testStartReturnsValidIdentifier() async throws {
    let backgroundTask = BackgroundTask.start(withName: "TestTask")

    #expect(backgroundTask.id != .invalid)
    #expect(backgroundTask.id.rawValue > 0)

    backgroundTask.end()
  }

  @Test("that task name is preserved")
  func testTaskNameIsPreserved() async throws {
    let taskName = "MyCustomTaskName"
    let backgroundTask = BackgroundTask.start(withName: taskName)

    #expect(backgroundTask.name == taskName)

    backgroundTask.end()
  }

  // MARK: - End Tests

  @Test("that ending a background task calls endBackgroundTask")
  func testEndCallsEndBackgroundTask() async throws {
    let backgroundTask = BackgroundTask.start(withName: "TestTask")
    fakeApplication.clearAllCalls()

    backgroundTask.end()

    let call = try fakeApplication.expectCall(
      methodName: "endBackgroundTask",
      parameters: Int.self
    )
    #expect(call.parameters > 0)
    #expect(backgroundTask.id == .invalid)
    #expect(fakeApplication.activeTaskCount == 0)
  }

  @Test("that ending a task twice only calls endBackgroundTask once")
  func testEndingTwiceOnlyCallsOnce() async throws {
    let backgroundTask = BackgroundTask.start(withName: "TestTask")
    fakeApplication.clearAllCalls()

    backgroundTask.end()
    backgroundTask.end()

    _ = try fakeApplication.expectCalls(methodName: "endBackgroundTask", count: 1)
  }

  @Test("that ending sets id to invalid")
  func testEndSetsIdToInvalid() async throws {
    let backgroundTask = BackgroundTask.start(withName: "TestTask")
    #expect(backgroundTask.id != .invalid)

    backgroundTask.end()
    #expect(backgroundTask.id == .invalid)
  }

  // MARK: - Expiration Handler Tests

  @Test("that expiration handler ends the task")
  func testExpirationHandlerEndsTask() async throws {
    let backgroundTask = BackgroundTask.start(withName: "TestTask")
    let taskId = backgroundTask.id
    #expect(taskId != .invalid)
    #expect(fakeApplication.hasActiveTask(identifier: taskId))

    fakeApplication.clearAllCalls()

    fakeApplication.expireTask(taskId)

    let call = try fakeApplication.expectCall(
      methodName: "endBackgroundTask",
      parameters: Int.self
    )
    #expect(call.parameters == taskId.rawValue)
    #expect(backgroundTask.id == .invalid)
  }

  @Test("that expiration runs onExpiration before ending the task")
  func testExpirationRunsOnExpirationBeforeEnding() async throws {
    let endCallsAtExpiration = ThreadSafe<Int?>(nil)
    let backgroundTask = BackgroundTask.start(withName: "TestTask") { [fakeApplication] in
      endCallsAtExpiration(
        fakeApplication.allCallsInOrder.count { $0.methodName == "endBackgroundTask" }
      )
    }

    fakeApplication.expireTask(backgroundTask.id)

    #expect(endCallsAtExpiration() == 0)
    _ = try fakeApplication.expectCalls(methodName: "endBackgroundTask", count: 1)
    #expect(backgroundTask.id == .invalid)
  }

  @Test("that expiration handler handles already invalid task gracefully")
  func testExpirationHandlerHandlesAlreadyInvalidTask() async throws {
    let backgroundTask = BackgroundTask.start(withName: "TestTask")
    let taskId = backgroundTask.id

    backgroundTask.end()
    #expect(backgroundTask.id == .invalid)

    fakeApplication.clearAllCalls()

    fakeApplication.expireTask(taskId)

    try fakeApplication.expectNoCall(methodName: "endBackgroundTask")
  }

  @Test("that a task's begin, expiration, and end reach the launch's record")
  func testLifecycleReachesLaunchRecord() async throws {
    let held = BackgroundTask.start(withName: "Held")
    let expired = BackgroundTask.start(withName: "Expired")
    let ended = BackgroundTask.start(withName: "Ended")
    fakeApplication.expireTask(expired.id)
    ended.end()

    let whileHeld = try LaunchTimeline.laterLaunchExecutions()
    held.end()
    let afterEnd = try LaunchTimeline.laterLaunchExecutions()

    let heldExecution = try #require(whileHeld.execution(named: "Held"))
    #expect(heldExecution.kind == "uiApplication")
    #expect(heldExecution.heldAtExit == 1)
    #expect(heldExecution.lastEnded == nil)
    let expiredExecution = try #require(whileHeld.execution(named: "Expired"))
    #expect(expiredExecution.heldAtExit == 0)
    #expect(expiredExecution.expirations == 1)
    #expect(expiredExecution.lastExpired != nil)
    #expect(expiredExecution.lastEnded != nil)
    let endedExecution = try #require(whileHeld.execution(named: "Ended"))
    #expect(endedExecution.heldAtExit == 0)
    #expect(endedExecution.expirations == 0)
    #expect(afterEnd.execution(named: "Held")?.heldAtExit == 0)
  }

  // MARK: - Background Time Tests

  @Test(
    "that no task is held while the background time that expired one runs out",
    arguments: [3.6, 5.1]
  )
  func testNoTaskIsHeldAfterExpiration(estimatedTime: TimeInterval) async throws {
    let expired = BackgroundTask.start(withName: "Expired")
    fakeApplication.backgroundTimeRemaining = 5
    fakeApplication.expireTask(expired.id)

    fakeApplication.backgroundTimeRemaining = estimatedTime
    let late = BackgroundTask.start(withName: "Late")

    #expect(late.id == .invalid)
    #expect(fakeApplication.activeTaskCount == 0)
    #expect(try LaunchTimeline.laterLaunchExecutions().execution(named: "Late") == nil)

    fakeApplication.clearAllCalls()
    late.end()
    try fakeApplication.expectNoCall(methodName: "endBackgroundTask")
  }

  @Test(
    "that no task is held in a grant's last seconds, though none expired",
    arguments: [0, 1, 5.1]
  )
  func testNoTaskIsHeldInLastSeconds(remainingTime: TimeInterval) async throws {
    fakeApplication.backgroundTimeRemaining = remainingTime
    let late = BackgroundTask.start(withName: "Late")

    #expect(late.id == .invalid)
    #expect(fakeApplication.activeTaskCount == 0)
  }

  @Test("that a task is held when iOS grants time only as it begins")
  func testTaskIsHeldWhenBeginningItBringsTime() async throws {
    fakeApplication.backgroundTimeRemaining = 0
    fakeApplication.backgroundTimeGrantedToNextTask = 30
    let granted = BackgroundTask.start(withName: "Granted")

    #expect(fakeApplication.hasActiveTask(identifier: granted.id))
    #expect(
      try LaunchTimeline.laterLaunchExecutions().execution(named: "Granted")?.heldAtExit == 1
    )
    granted.end()
  }

  @Test(
    "that tasks are held again once iOS grants more background time",
    arguments: [30, TimeInterval.greatestFiniteMagnitude]
  )
  func testTasksAreHeldOnceTimeIsRenewed(renewedTime: TimeInterval) async throws {
    let expired = BackgroundTask.start(withName: "Expired")
    fakeApplication.backgroundTimeRemaining = 5
    fakeApplication.expireTask(expired.id)

    fakeApplication.backgroundTimeRemaining = renewedTime
    let renewed = BackgroundTask.start(withName: "Renewed")
    #expect(fakeApplication.hasActiveTask(identifier: renewed.id))

    fakeApplication.backgroundTimeRemaining = 7
    let beforeNextExpiration = BackgroundTask.start(withName: "BeforeNextExpiration")
    #expect(fakeApplication.hasActiveTask(identifier: beforeNextExpiration.id))

    renewed.end()
    beforeNextExpiration.end()
  }

  // MARK: - Multiple Tasks Tests

  @Test("that multiple background tasks can run concurrently")
  func testMultipleTasksCanRunConcurrently() async throws {
    let task1 = BackgroundTask.start(withName: "Task1")
    let task2 = BackgroundTask.start(withName: "Task2")
    let task3 = BackgroundTask.start(withName: "Task3")

    #expect(task1.id != task2.id)
    #expect(task2.id != task3.id)
    #expect(task1.id != task3.id)
    #expect(fakeApplication.activeTaskCount == 3)

    task1.end()
    #expect(fakeApplication.activeTaskCount == 2)

    task2.end()
    #expect(fakeApplication.activeTaskCount == 1)

    task3.end()
    #expect(fakeApplication.activeTaskCount == 0)
  }

  @Test("that expiring all tasks ends all active tasks")
  func testExpireAllTasksEndsAllActiveTasks() async throws {
    let task1 = BackgroundTask.start(withName: "Task1")
    let task2 = BackgroundTask.start(withName: "Task2")

    #expect(fakeApplication.activeTaskCount == 2)
    #expect(task1.id != .invalid)
    #expect(task2.id != .invalid)

    fakeApplication.expireAllTasks()

    #expect(fakeApplication.activeTaskCount == 0)
    #expect(task1.id == .invalid)
    #expect(task2.id == .invalid)
  }

  // MARK: - Default Name Tests

  @Test("that default function name is used when no name provided")
  func testDefaultFunctionNameIsUsed() async throws {
    let backgroundTask = BackgroundTask.start()

    let call = try fakeApplication.expectCall(
      methodName: "beginBackgroundTask",
      parameters: String?.self
    )
    #expect(call.parameters == "testDefaultFunctionNameIsUsed()")

    backgroundTask.end()
  }

  // MARK: - Tasks for the Package

  @Test("that a task started for the package is held until it ends")
  func testPackageTaskIsHeldUntilItEnds() async throws {
    let backgroundTask = Container.shared.startBackgroundTask()("PackageTask", nil)
    let taskID = try #require(fakeApplication.taskIdentifiers(named: "PackageTask").first)
    #expect(backgroundTask.isHeld)
    #expect(fakeApplication.hasActiveTask(identifier: taskID))

    backgroundTask.end()

    #expect(!backgroundTask.isHeld)
    #expect(!fakeApplication.hasActiveTask(identifier: taskID))
  }

  @Test("that the package learns when its task expires, and that the next gets no time")
  func testPackageLearnsOfExpiration() async throws {
    let expirationCount = ThreadSafe(0)
    let expired = Container.shared.startBackgroundTask()("Expired") { expirationCount { $0 += 1 } }
    fakeApplication.backgroundTimeRemaining = 5

    fakeApplication.expireAllTasks()
    #expect(expirationCount() == 1)
    #expect(!expired.isHeld)

    #expect(!Container.shared.startBackgroundTask()("Late", nil).isHeld)
  }
}
