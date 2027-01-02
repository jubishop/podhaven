// Copyright Justin Bishop, 2026

public import FactoryKit
public import Foundation
public import PodHavenData
import PodHavenKit
public import Semaphore
import Testing

extension Container {
  public var fakeBGTaskScheduler: Factory<FakeBGTaskScheduler> {
    Factory(self) { FakeBGTaskScheduler() }.scope(.cached)
  }
}

public struct RecordedBGTaskRegistration: Sendable {
  public let identifier: String
  public let usesDefaultQueue: Bool
}

public final class FakeBGTask: BGTaskHandling, Sendable {
  public let completed = AsyncLatch<Void>()

  private let onCompletion: (@Sendable () -> Void)?
  private let _expirationHandler = ThreadSafe<(@Sendable () -> Void)?>(nil)
  private let _completionResults = ThreadSafe<[Bool]>([])
  private let _completionBasePriorities = ThreadSafe<[TaskPriority?]>([])

  public init(onCompletion: (@Sendable () -> Void)? = nil) {
    self.onCompletion = onCompletion
  }

  public func setExpirationHandler(_ handler: @escaping @Sendable () -> Void) {
    _expirationHandler(handler)
  }

  public func setTaskCompleted(success: Bool) {
    onCompletion?()
    _completionBasePriorities { $0.append(Task.basePriority) }
    _completionResults { $0.append(success) }
    completed.open()
  }

  public var completionCount: Int { _completionResults().count }
  public var completionResults: [Bool] { _completionResults() }
  public var completionBasePriorities: [TaskPriority?] { _completionBasePriorities() }
  public var hasExpirationHandler: Bool { _expirationHandler() != nil }

  public func expire() {
    _expirationHandler()?()
  }
}

public final class FakeBGTaskScheduler: BGTaskScheduling, Sendable {
  private enum SubmissionError: Error {
    case unregisteredIdentifier(String)
  }

  private let _registrations = ThreadSafe<[RecordedBGTaskRegistration]>([])
  private let _submissions = ThreadSafe<[BackgroundTaskRequest]>([])
  private let _pendingRequests = ThreadSafe<[String: BackgroundTaskRequest]>([:])
  private let _launchHandlers = ThreadSafe<[String: @Sendable (any BGTaskHandling) -> Void]>([:])
  private let _pendingTaskRequestsCallCount = ThreadSafe<Int>(0)
  private let _cancelledIdentifiers = ThreadSafe<[String]>([])

  private let _registerResult = ThreadSafe<Bool>(true)
  private let _beforeRegistration = ThreadSafe<(@Sendable () -> Void)?>(nil)
  private let _submitError = ThreadSafe<(any Error)?>(nil)
  private let _deliverPendingRequestsAsynchronously = ThreadSafe<Bool>(false)
  private let _pendingRequestDeliveryGate = ThreadSafe<AsyncSemaphore?>(nil)
  private let _heldSubmissions = ThreadSafe<[@Sendable () -> Void]?>(nil)

  // MARK: - Protocol Methods

  @discardableResult
  public func register(
    forTaskWithIdentifier identifier: String,
    using queue: DispatchQueue?,
    launchHandler: @escaping @Sendable (any BGTaskHandling) -> Void
  ) -> Bool {
    _registrations {
      $0.append(
        RecordedBGTaskRegistration(
          identifier: identifier,
          usesDefaultQueue: queue == nil
        )
      )
    }

    _beforeRegistration()?()
    let registerResult = _registerResult()
    guard registerResult else { return false }

    _launchHandlers { $0[identifier] = launchHandler }
    return true
  }

  public func submitTaskRequest(
    _ taskRequest: BackgroundTaskRequest,
    completionHandler: @escaping @Sendable ((any Error)?) -> Void
  ) {
    let land: @Sendable () -> Void = { completionHandler(self.land(taskRequest)) }
    let isHeld = _heldSubmissions { heldSubmissions in
      heldSubmissions?.append(land)
      return heldSubmissions != nil
    }
    if !isHeld { land() }
  }

  private func land(_ request: BackgroundTaskRequest) -> (any Error)? {
    guard _launchHandlers()[request.identifier] != nil else {
      Issue.record("Background task submitted before handler registration: \(request.identifier)")
      return SubmissionError.unregisteredIdentifier(request.identifier)
    }
    if let error = _submitError() { return error }

    _submissions { $0.append(request) }
    _pendingRequests { $0[request.identifier] = request }
    return nil
  }

  public func cancel(taskRequestWithIdentifier identifier: String) {
    _cancelledIdentifiers { $0.append(identifier) }
    _pendingRequests { $0.removeValue(forKey: identifier) }
  }

  public func getPendingTaskRequests(
    completionHandler: @escaping @Sendable ([BackgroundTaskRequest]) -> Void
  ) {
    _pendingTaskRequestsCallCount { $0 += 1 }

    let pendingRequests = Array(_pendingRequests().values)
    if let gate = _pendingRequestDeliveryGate() {
      Task {
        await gate.wait()
        completionHandler(pendingRequests)
      }
      return
    }
    if _deliverPendingRequestsAsynchronously() {
      Task {
        completionHandler(pendingRequests)
      }
      return
    }

    completionHandler(pendingRequests)
  }

  // MARK: - Getters

  public var registrations: [RecordedBGTaskRegistration] { _registrations() }
  public var submissions: [BackgroundTaskRequest] { _submissions() }
  public var pendingIdentifiers: Set<String> { Set(_pendingRequests().keys) }
  public var pendingTaskRequestsCallCount: Int { _pendingTaskRequestsCallCount() }
  public var cancelledIdentifiers: [String] { _cancelledIdentifiers() }

  // MARK: - Setters

  public func setRegisterResult(_ result: Bool) {
    _registerResult(result)
  }

  public func setBeforeRegistration(_ action: (@Sendable () -> Void)?) {
    _beforeRegistration(action)
  }

  public func setSubmitError(_ error: (any Error)?) {
    _submitError { $0 = error }
  }

  public func setPendingIdentifiers(_ identifiers: Set<String>) {
    _pendingRequests {
      $0 = Dictionary(
        uniqueKeysWithValues: identifiers.map {
          ($0, BackgroundTaskRequest(identifier: $0, type: .appRefresh, earliestBeginDate: nil))
        }
      )
    }
  }

  public func addPendingIdentifier(_ identifier: String) {
    _pendingRequests {
      $0[identifier] = BackgroundTaskRequest(
        identifier: identifier,
        type: .appRefresh,
        earliestBeginDate: nil
      )
    }
  }

  public func setDeliverPendingRequestsAsynchronously(_ asyncDelivery: Bool) {
    _deliverPendingRequestsAsynchronously(asyncDelivery)
  }

  public func setPendingRequestDeliveryGate(_ gate: AsyncSemaphore?) {
    _pendingRequestDeliveryGate(gate)
  }

  // The system lands a submission some time after the call that made it.
  public func holdSubmissions() {
    _heldSubmissions([])
  }

  public func landHeldSubmissions() {
    let heldSubmissions = _heldSubmissions { heldSubmissions in
      defer { heldSubmissions = nil }
      return heldSubmissions ?? []
    }
    for land in heldSubmissions { land() }
  }

  // MARK: - Test Helpers

  public func launchTask(
    withIdentifier identifier: String,
    onCompletion: (@Sendable () -> Void)? = nil
  ) -> FakeBGTask? {
    guard let launchHandler = _launchHandlers()[identifier] else { return nil }

    _pendingRequests { $0.removeValue(forKey: identifier) }

    let task = FakeBGTask(onCompletion: onCompletion)
    launchHandler(task)
    return task
  }

  public func reset() {
    _registrations { $0.removeAll() }
    _submissions { $0.removeAll() }
    _pendingRequests { $0.removeAll() }
    _launchHandlers { $0.removeAll() }
    _pendingTaskRequestsCallCount(0)
    _cancelledIdentifiers { $0.removeAll() }
    _registerResult(true)
    _beforeRegistration(nil)
    _submitError { $0 = nil }
    _deliverPendingRequestsAsynchronously(false)
    _pendingRequestDeliveryGate(nil)
    _heldSubmissions(nil)
  }
}
