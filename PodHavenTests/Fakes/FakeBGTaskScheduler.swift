// Copyright Justin Bishop, 2026

import BackgroundTasks
import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import Semaphore
import Testing

@testable import PodHaven

extension Container {
  var fakeBGTaskScheduler: Factory<FakeBGTaskScheduler> {
    Factory(self) { FakeBGTaskScheduler() }.scope(.cached)
  }
}

struct RecordedBGTaskRegistration: Sendable {
  let identifier: String
  let usesDefaultQueue: Bool
}

struct RecordedBGTaskRequest: Sendable {
  let identifier: String
  let earliestBeginDate: Date?
  let isProcessing: Bool
  let requiresNetworkConnectivity: Bool

  init(
    identifier: String,
    earliestBeginDate: Date? = nil,
    isProcessing: Bool = false,
    requiresNetworkConnectivity: Bool = false
  ) {
    self.identifier = identifier
    self.earliestBeginDate = earliestBeginDate
    self.isProcessing = isProcessing
    self.requiresNetworkConnectivity = requiresNetworkConnectivity
  }

  init(from request: BGTaskRequest) {
    self.identifier = request.identifier
    self.earliestBeginDate = request.earliestBeginDate
    if let processing = request as? BGProcessingTaskRequest {
      self.isProcessing = true
      self.requiresNetworkConnectivity = processing.requiresNetworkConnectivity
    } else {
      self.isProcessing = false
      self.requiresNetworkConnectivity = false
    }
  }

  func makeRequest() -> BGTaskRequest {
    let request: BGTaskRequest
    if isProcessing {
      let processing = BGProcessingTaskRequest(identifier: identifier)
      processing.requiresNetworkConnectivity = requiresNetworkConnectivity
      processing.requiresExternalPower = false
      request = processing
    } else {
      request = BGAppRefreshTaskRequest(identifier: identifier)
    }
    request.earliestBeginDate = earliestBeginDate
    return request
  }
}

final class FakeBGTask: BGTaskHandling, Sendable {
  let completed = AsyncLatch<Void>()

  private let onCompletion: (@Sendable () -> Void)?
  private let _expirationHandler = ThreadSafe<(@Sendable () -> Void)?>(nil)
  private let _completionResults = ThreadSafe<[Bool]>([])
  private let _completionBasePriorities = ThreadSafe<[TaskPriority?]>([])

  init(onCompletion: (@Sendable () -> Void)? = nil) {
    self.onCompletion = onCompletion
  }

  func setExpirationHandler(_ handler: @escaping @Sendable () -> Void) {
    _expirationHandler(handler)
  }

  func setTaskCompleted(success: Bool) {
    onCompletion?()
    _completionBasePriorities { $0.append(Task.basePriority) }
    _completionResults { $0.append(success) }
    completed.open()
  }

  var completionCount: Int { _completionResults().count }
  var completionResults: [Bool] { _completionResults() }
  var completionBasePriorities: [TaskPriority?] { _completionBasePriorities() }
  var hasExpirationHandler: Bool { _expirationHandler() != nil }

  func expire() {
    _expirationHandler()?()
  }
}

final class FakeBGTaskScheduler: BGTaskScheduling, Sendable {
  private enum SubmissionError: Error {
    case unregisteredIdentifier(String)
  }

  private let _registrations = ThreadSafe<[RecordedBGTaskRegistration]>([])
  private let _submissions = ThreadSafe<[RecordedBGTaskRequest]>([])
  private let _pendingRequests = ThreadSafe<[String: RecordedBGTaskRequest]>([:])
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
  func register(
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

  func submitTaskRequest(
    _ taskRequest: BGTaskRequest,
    completionHandler: @escaping @Sendable ((any Error)?) -> Void
  ) {
    let recordedRequest = RecordedBGTaskRequest(from: taskRequest)
    let land: @Sendable () -> Void = { completionHandler(self.land(recordedRequest)) }
    let isHeld = _heldSubmissions { heldSubmissions in
      heldSubmissions?.append(land)
      return heldSubmissions != nil
    }
    if !isHeld { land() }
  }

  private func land(_ request: RecordedBGTaskRequest) -> (any Error)? {
    guard _launchHandlers()[request.identifier] != nil else {
      Issue.record("Background task submitted before handler registration: \(request.identifier)")
      return SubmissionError.unregisteredIdentifier(request.identifier)
    }
    if let error = _submitError() { return error }

    _submissions { $0.append(request) }
    _pendingRequests { $0[request.identifier] = request }
    return nil
  }

  func cancel(taskRequestWithIdentifier identifier: String) {
    _cancelledIdentifiers { $0.append(identifier) }
    _pendingRequests { $0.removeValue(forKey: identifier) }
  }

  func getPendingTaskRequests(
    completionHandler: @escaping @Sendable ([BGTaskRequest]) -> Void
  ) {
    _pendingTaskRequestsCallCount { $0 += 1 }

    let pendingRequests = Array(_pendingRequests().values)
    if let gate = _pendingRequestDeliveryGate() {
      Task {
        await gate.wait()
        completionHandler(pendingRequests.map { $0.makeRequest() })
      }
      return
    }
    if _deliverPendingRequestsAsynchronously() {
      Task {
        completionHandler(pendingRequests.map { $0.makeRequest() })
      }
      return
    }

    completionHandler(pendingRequests.map { $0.makeRequest() })
  }

  // MARK: - Getters

  var registrations: [RecordedBGTaskRegistration] { _registrations() }
  var submissions: [RecordedBGTaskRequest] { _submissions() }
  var pendingIdentifiers: Set<String> { Set(_pendingRequests().keys) }
  var pendingTaskRequestsCallCount: Int { _pendingTaskRequestsCallCount() }
  var cancelledIdentifiers: [String] { _cancelledIdentifiers() }

  // MARK: - Setters

  func setRegisterResult(_ result: Bool) {
    _registerResult(result)
  }

  func setBeforeRegistration(_ action: (@Sendable () -> Void)?) {
    _beforeRegistration(action)
  }

  func setSubmitError(_ error: (any Error)?) {
    _submitError { $0 = error }
  }

  func setPendingIdentifiers(_ identifiers: Set<String>) {
    _pendingRequests {
      $0 = Dictionary(
        uniqueKeysWithValues: identifiers.map {
          ($0, RecordedBGTaskRequest(identifier: $0))
        }
      )
    }
  }

  func addPendingIdentifier(
    _ identifier: String,
    earliestBeginDate: Date? = nil,
    isProcessing: Bool = false,
    requiresNetworkConnectivity: Bool = false
  ) {
    _pendingRequests {
      $0[identifier] = RecordedBGTaskRequest(
        identifier: identifier,
        earliestBeginDate: earliestBeginDate,
        isProcessing: isProcessing,
        requiresNetworkConnectivity: requiresNetworkConnectivity
      )
    }
  }

  func setDeliverPendingRequestsAsynchronously(_ asyncDelivery: Bool) {
    _deliverPendingRequestsAsynchronously(asyncDelivery)
  }

  func setPendingRequestDeliveryGate(_ gate: AsyncSemaphore?) {
    _pendingRequestDeliveryGate(gate)
  }

  // The system lands a submission some time after the call that made it.
  func holdSubmissions() {
    _heldSubmissions([])
  }

  func landHeldSubmissions() {
    let heldSubmissions = _heldSubmissions { heldSubmissions in
      defer { heldSubmissions = nil }
      return heldSubmissions ?? []
    }
    for land in heldSubmissions { land() }
  }

  // MARK: - Test Helpers

  func launchTask(
    withIdentifier identifier: String,
    onCompletion: (@Sendable () -> Void)? = nil
  ) -> FakeBGTask? {
    guard let launchHandler = _launchHandlers()[identifier] else { return nil }

    _pendingRequests { $0.removeValue(forKey: identifier) }

    let task = FakeBGTask(onCompletion: onCompletion)
    launchHandler(task)
    return task
  }

  func reset() {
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
