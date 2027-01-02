// Copyright Justin Bishop, 2026

import BackgroundTasks
import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Semaphore
import Testing

@testable import PodHaven

@Suite("of BackgroundTaskScheduler tests", .container, .timeLimit(.minutes(5)))
struct BackgroundTaskSchedulerTests {
  @DynamicInjected(\.bgTaskScheduler) private var bgTaskScheduler
  @DynamicInjected(\.fakeBGTaskScheduler) private var fake

  private static let testIdentifier = "test.bgScheduler"

  private func makeScheduler(
    identifier: String = Self.testIdentifier,
    cadence: Duration = .hours(1),
    taskType: BackgroundTaskType = .appRefresh,
    schedulingMode: BackgroundTaskSchedulingMode = .periodic,
    expirationBehavior: BackgroundTaskExpirationBehavior = .completeImmediately
  ) -> BackgroundTaskScheduler {
    BackgroundTaskScheduler(
      identifier: identifier,
      cadence: cadence,
      taskType: taskType,
      executionPriority: .background,
      schedulingMode: schedulingMode,
      expirationBehavior: expirationBehavior
    )
  }

  private func registerWithoutSubmitting(_ scheduler: BackgroundTaskScheduler) {
    fake.addPendingIdentifier(Self.testIdentifier)
    scheduler.register { complete in complete(true) }
    fake.setPendingIdentifiers([])
  }

  enum PriorityOverride: CaseIterable, Sendable {
    case unchanged
    case high
    case inherit

    func resolve(_ requested: TaskPriority?) -> TaskPriority? {
      switch self {
      case .unchanged: requested
      case .high: .high
      case .inherit: nil
      }
    }
  }

  @Test(
    "execution applies each requested priority and injected override",
    arguments: [TaskPriority.background, .utility],
    PriorityOverride.allCases
  )
  func executionPriority(priority: TaskPriority, override: PriorityOverride) async throws {
    let requests = ThreadSafe<[TaskPriority?]>([])
    Container.shared.taskPriority
      .context(.test) {
        { requested in
          requests { $0.append(requested) }
          return override.resolve(requested)
        }
      }
      .reset(.scope)
    let scheduler = BackgroundTaskScheduler(
      identifier: Self.testIdentifier,
      cadence: .hours(1),
      taskType: .appRefresh,
      executionPriority: priority
    )
    scheduler.register { complete in complete(true) }
    let expectedPriority = override.resolve(priority) ?? Task.currentPriority
    let task = try #require(fake.launchTask(withIdentifier: Self.testIdentifier))
    defer { task.expire() }
    try await task.completed.wait()
    #expect(requests() == [priority])
    #expect(task.completionResults == [true])
    #expect(task.completionBasePriorities == [expectedPriority])
  }

  // MARK: - Register

  @Test("register calls BGTaskScheduler.register with the correct identifier")
  func registerCallsSystemRegisterWithCorrectIdentifier() throws {
    let scheduler = makeScheduler()

    scheduler.register { complete in complete(true) }

    let registration = try #require(fake.registrations.first)
    #expect(fake.registrations.count == 1)
    #expect(registration.identifier == Self.testIdentifier)
    #expect(registration.usesDefaultQueue == true)
  }

  @Test("register is idempotent")
  func registerIsIdempotent() {
    let scheduler = makeScheduler()

    scheduler.register { complete in complete(true) }
    scheduler.register { complete in complete(true) }

    #expect(fake.registrations.count == 1)
  }

  @Test("register schedules next task after registration")
  func registerSchedulesNext() throws {
    let scheduler = makeScheduler()

    scheduler.register { complete in complete(true) }

    let submission = try #require(fake.submissions.first)
    #expect(fake.submissions.count == 1)
    #expect(submission.identifier == Self.testIdentifier)
  }

  @Test("register does not schedule tasks when registration fails")
  func registerDoesNotScheduleOnFailure() {
    let scheduler = makeScheduler()
    fake.setRegisterResult(false)

    scheduler.register { complete in complete(true) }

    #expect(fake.registrations.count == 1)
    #expect(fake.submissions.isEmpty)
    if case .some = fake.launchTask(withIdentifier: Self.testIdentifier) {
      Issue.record("Failed registrations should not install a launch handler")
    }
  }

  @Test("launching a registered task runs the execution task and reschedules")
  func launchingRegisteredTaskRunsExecutionTaskAndReschedules() async throws {
    let scheduler = makeScheduler(cadence: .seconds(0))
    let executionRan = ActorContainer<Bool>()

    scheduler.register { complete in
      await executionRan.set(true)
      complete(true)
    }

    #expect(fake.submissions.count == 1)

    let task = try #require(fake.launchTask(withIdentifier: Self.testIdentifier))
    #expect(task.hasExpirationHandler == true)

    try await executionRan.waitForEqual(to: true)
    try await Wait.until(
      { task.completionResults == [true] },
      {
        """
        Expected launch task to complete once with success, got \(task.completionResults)
        """
      }
    )
    try await Wait.until(
      { fake.submissions.count == 2 },
      { "Expected reschedule after launch, got \(fake.submissions.count) submissions" }
    )

    #expect(fake.pendingIdentifiers.contains(Self.testIdentifier))
  }

  @Test("expiration completes immediately while cancelled work cleans up")
  func expirationCompletesImmediatelyWhileCancelledWorkCleansUp() async throws {
    let scheduler = makeScheduler(cadence: .seconds(0))
    let executionStarted = ActorContainer<Bool>()
    let cancellationStarted = AsyncSemaphore(value: 0)
    let cancellationRelease = AsyncSemaphore(value: 0)

    scheduler.register { _ in
      await withTaskCancellationHandler {
        await executionStarted.set(true)
        await cancellationRelease.wait()
      } onCancel: {
        cancellationStarted.signal()
      }
    }

    let task = try #require(fake.launchTask(withIdentifier: Self.testIdentifier))

    try await executionStarted.waitForEqual(to: true)

    task.expire()
    task.expire()

    try await cancellationStarted.waitUnlessCancelled()
    do {
      try await Wait.until(
        { task.completionResults == [false] },
        { "Expected expiration to complete before cleanup, got \(task.completionResults)" }
      )
    } catch {
      cancellationRelease.signal()
      try await Wait.until(
        { task.completionResults == [false] },
        { "Expected released cleanup to complete, got \(task.completionResults)" }
      )
      throw error
    }

    #expect(task.completionCount == 1)
    cancellationRelease.signal()
  }

  @Test("expiration completes while execution waits for a claimed lock")
  func expirationCompletesWhileExecutionWaitsForClaimedLock() async throws {
    let scheduler = makeScheduler(
      cadence: .seconds(0),
      expirationBehavior: .awaitCancellation
    )
    let lock = ThreadLock()
    let executionStarted = AsyncSemaphore(value: 0)
    #expect(lock.claim())

    scheduler.register { complete in
      executionStarted.signal()
      do {
        try await lock.waitForClaim()
        lock.release()
        complete(true)
      } catch is CancellationError {
        complete(false)
      } catch {
        Issue.record("Unexpected lock error: \(error)")
        complete(false)
      }
    }

    let task = try #require(fake.launchTask(withIdentifier: Self.testIdentifier))
    try await executionStarted.waitUnlessCancelled()
    task.expire()

    do {
      try await Wait.until(
        { task.completionResults == [false] },
        { "Expected the cancelled lock waiter to complete, got \(task.completionResults)" }
      )
    } catch {
      lock.release()
      try await Wait.until(
        { task.completionResults == [false] },
        { "Expected released lock waiter to complete, got \(task.completionResults)" }
      )
      throw error
    }

    #expect(lock.isClaimed)
    lock.release()
  }

  @Test("expiration overrides success reported during cancellation cleanup")
  func expirationOverridesSuccessDuringCancellationCleanup() async throws {
    let scheduler = makeScheduler(
      cadence: .seconds(0),
      expirationBehavior: .awaitCancellation
    )
    let executionStarted = ActorContainer<Bool>()
    let cancellationStarted = AsyncSemaphore(value: 0)
    let cancellationRelease = AsyncSemaphore(value: 0)

    scheduler.register { complete in
      await executionStarted.set(true)
      await withTaskCancellationHandler {
        await cancellationRelease.wait()
        complete(true)
      } onCancel: {
        cancellationStarted.signal()
      }
    }

    let task = try #require(fake.launchTask(withIdentifier: Self.testIdentifier))
    try await executionStarted.waitForEqual(to: true)

    task.expire()
    try await cancellationStarted.waitUnlessCancelled()
    #expect(task.completionResults.isEmpty)

    cancellationRelease.signal()
    try await Wait.until(
      { task.completionResults == [false] },
      { "Expected expiration to override cleanup success, got \(task.completionResults)" }
    )

    #expect(task.completionCount == 1)
  }

  @Test(
    "an execution's launch, expiration, and completion reach the launch's record",
    arguments: [
      (BackgroundTaskExpirationBehavior.completeImmediately, 0),
      (BackgroundTaskExpirationBehavior.awaitCancellation, 1),
    ]
  )
  func lifecycleReachesLaunchRecord(
    expirationBehavior: BackgroundTaskExpirationBehavior,
    heldAfterExpiration: Int
  ) async throws {
    let scheduler = makeScheduler(cadence: .seconds(0), expirationBehavior: expirationBehavior)
    let started = AsyncLatch<Void>()
    let release = AsyncSemaphore(value: 0)
    scheduler.register { complete in
      started.open()
      await release.wait()
      complete(true)
    }

    let task = try #require(fake.launchTask(withIdentifier: Self.testIdentifier))
    try await started.wait()
    let running = try LaunchTimeline.laterLaunchExecutions().execution(named: "bgScheduler")
    task.expire()
    let expired = try LaunchTimeline.laterLaunchExecutions().execution(named: "bgScheduler")
    release.signal()
    try await task.completed.wait()
    let completed = try LaunchTimeline.laterLaunchExecutions().execution(named: "bgScheduler")

    #expect(running?.kind == "bgTaskScheduler")
    #expect(running?.heldAtExit == 1)
    #expect(running?.expirations == 0)
    #expect(expired?.heldAtExit == heldAfterExpiration)
    #expect(expired?.expirations == 1)
    #expect(completed?.heldAtExit == 0)
    #expect(completed?.lastEnded != nil)
    #expect(task.completionCount == 1)
  }

  @Test("completion remains idempotent after execution completes")
  func completionRemainsIdempotentAfterExecutionCompletes() async throws {
    let scheduler = makeScheduler(cadence: .seconds(0))

    scheduler.register { complete in
      complete(true)
      complete(false)
    }

    let task = try #require(fake.launchTask(withIdentifier: Self.testIdentifier))

    try await Wait.until(
      { task.completionResults == [true] },
      { "Expected task to complete once with success, got \(task.completionResults)" }
    )

    task.expire()

    #expect(task.completionCount == 1)
    #expect(task.completionResults == [true])
  }

  // MARK: - Schedule Next If Needed

  @Test("scheduleNext submits when cadence has elapsed and no pending tasks")
  func scheduleNextSubmitsWhenReady() {
    let scheduler = makeScheduler(cadence: .seconds(1))
    registerWithoutSubmitting(scheduler)

    scheduler.scheduleNext()

    #expect(fake.submissions.count == 1)
  }

  @Test("scheduleNext submits when pending requests are returned asynchronously")
  func scheduleNextSupportsAsyncPendingRequestLookup() async throws {
    let scheduler = makeScheduler(cadence: .seconds(0))
    registerWithoutSubmitting(scheduler)
    fake.setDeliverPendingRequestsAsynchronously(true)

    scheduler.scheduleNext()

    try await Wait.until(
      { fake.submissions.count == 1 },
      { "Expected async pending lookup to schedule a request" }
    )
  }

  @Test("scheduleNext skips when task is already pending")
  func scheduleNextSkipsWhenPending() {
    let scheduler = makeScheduler(cadence: .seconds(0))
    registerWithoutSubmitting(scheduler)
    fake.addPendingIdentifier(Self.testIdentifier)

    scheduler.scheduleNext()

    #expect(fake.submissions.isEmpty)
  }

  @Test("scheduleNext ignores pending tasks with different identifiers")
  func scheduleNextIgnoresOtherPending() {
    let scheduler = makeScheduler(cadence: .seconds(0))
    registerWithoutSubmitting(scheduler)
    fake.addPendingIdentifier("some.other.identifier")

    scheduler.scheduleNext()

    #expect(fake.submissions.count == 1)
  }

  @Test("on-demand scheduling submits and cancels with work availability")
  func onDemandSchedulingTracksWorkAvailability() {
    let hasWork = ThreadSafe(false)
    let scheduler = makeScheduler(schedulingMode: .onDemand { hasWork() })

    scheduler.register { complete in complete(true) }
    #expect(fake.submissions.isEmpty)

    hasWork(true)
    scheduler.scheduleNext()
    #expect(fake.pendingIdentifiers.contains(Self.testIdentifier))

    hasWork(false)
    scheduler.scheduleNext()
    #expect(!fake.pendingIdentifiers.contains(Self.testIdentifier))
  }

  @Test("on-demand scheduling rechecks work after the pending-request lookup")
  func onDemandSchedulingRechecksAfterPendingLookup() async throws {
    let hasWork = ThreadSafe(true)
    let deliveryGate = AsyncSemaphore(value: 0)
    let scheduler = makeScheduler(schedulingMode: .onDemand { hasWork() })
    registerWithoutSubmitting(scheduler)
    fake.setPendingRequestDeliveryGate(deliveryGate)

    scheduler.scheduleNext()
    hasWork(false)
    deliveryGate.signal()

    try await Wait.until(
      { fake.cancelledIdentifiers.contains(Self.testIdentifier) },
      { "Expected on-demand scheduling to cancel after work cleared" }
    )
    #expect(fake.submissions.isEmpty)
  }

  @Test("work cleared while a submission is in flight cancels it once it lands")
  func onDemandSchedulingCancelsSubmissionInFlight() {
    let hasWork = ThreadSafe(true)
    let scheduler = makeScheduler(schedulingMode: .onDemand { hasWork() })
    registerWithoutSubmitting(scheduler)
    fake.holdSubmissions()

    scheduler.scheduleNext()
    hasWork(false)
    scheduler.scheduleNext()
    #expect(fake.cancelledIdentifiers == [Self.testIdentifier])
    #expect(fake.submissions.isEmpty)

    fake.landHeldSubmissions()
    #expect(fake.submissions.count == 1)
    #expect(fake.cancelledIdentifiers == [Self.testIdentifier, Self.testIdentifier])
    #expect(fake.pendingIdentifiers.isEmpty)
  }

  // MARK: - Task Type

  @Test("scheduling a processing task submits a processing request")
  func schedulingProcessingTask() throws {
    let scheduler = makeScheduler(
      cadence: .seconds(0),
      taskType: .processing(requiresNetworkConnectivity: true)
    )
    registerWithoutSubmitting(scheduler)

    scheduler.scheduleNext()

    let submission = try #require(fake.submissions.first)
    #expect(submission.isProcessing == true)
    #expect(submission.requiresNetworkConnectivity == true)
  }

  @Test("scheduling an app refresh task submits a non-processing request")
  func schedulingAppRefreshTask() throws {
    let scheduler = makeScheduler(cadence: .seconds(0), taskType: .appRefresh)
    registerWithoutSubmitting(scheduler)

    scheduler.scheduleNext()

    let submission = try #require(fake.submissions.first)
    #expect(submission.isProcessing == false)
  }

  @Test("scheduling sets earliestBeginDate based on cadence")
  func schedulingSetsEarliestBeginDate() throws {
    let cadence: Duration = .minutes(30)
    let scheduler = makeScheduler(cadence: cadence, taskType: .appRefresh)
    registerWithoutSubmitting(scheduler)

    let before = Date.now
    scheduler.scheduleNext()
    let after = Date.now

    let submission = try #require(fake.submissions.first)
    if let beginDate = submission.earliestBeginDate {
      let expectedEarliest = before.addingTimeInterval(cadence.asTimeInterval)
      let expectedLatest = after.addingTimeInterval(cadence.asTimeInterval)
      #expect(beginDate >= expectedEarliest)
      #expect(beginDate <= expectedLatest)
    } else {
      Issue.record("earliestBeginDate should not be nil")
    }
  }

  // MARK: - Submit Error Handling

  @Test("scheduling handles submit error gracefully")
  func schedulingHandlesSubmitError() {
    let scheduler = makeScheduler(cadence: .seconds(0))
    registerWithoutSubmitting(scheduler)
    fake.setSubmitError(TestError.simulatedFailure)

    scheduler.scheduleNext()

    #expect(fake.submissions.isEmpty)
  }

  @Test("scheduling does not add to pending when submit fails")
  func schedulingDoesNotPendOnFailure() {
    let scheduler = makeScheduler(cadence: .seconds(0))
    registerWithoutSubmitting(scheduler)
    fake.setSubmitError(TestError.simulatedFailure)

    scheduler.scheduleNext()

    #expect(fake.pendingIdentifiers.isEmpty)
  }

  // MARK: - BackgroundTaskType

  @Test(
    "makeRequest creates the correct request type",
    arguments: [
      (BackgroundTaskType.appRefresh, false),
      (BackgroundTaskType.processing(requiresNetworkConnectivity: false), true),
      (BackgroundTaskType.processing(requiresNetworkConnectivity: true), true),
    ]
  )
  func makeRequestCreatesCorrectType(taskType: BackgroundTaskType, expectProcessing: Bool) {
    let request = taskType.makeRequest(identifier: "test.id")

    if expectProcessing {
      #expect(request is BGProcessingTaskRequest)
    } else {
      #expect(request is BGAppRefreshTaskRequest)
    }
  }

  @Test("processing request sets requiresNetworkConnectivity")
  func processingRequestSetsNetworkConnectivity() throws {
    let request = BackgroundTaskType.processing(requiresNetworkConnectivity: true)
      .makeRequest(identifier: "test.id")

    let processing = try #require(request as? BGProcessingTaskRequest)
    #expect(processing.requiresNetworkConnectivity == true)
    #expect(processing.requiresExternalPower == false)
  }

  @Test("processing request without network does not require connectivity")
  func processingRequestWithoutNetwork() throws {
    let request = BackgroundTaskType.processing(requiresNetworkConnectivity: false)
      .makeRequest(identifier: "test.id")

    let processing = try #require(request as? BGProcessingTaskRequest)
    #expect(processing.requiresNetworkConnectivity == false)
  }
}
