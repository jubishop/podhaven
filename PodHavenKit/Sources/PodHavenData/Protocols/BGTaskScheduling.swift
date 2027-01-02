// Copyright Justin Bishop, 2026

public import Foundation

#if os(iOS)
package import BackgroundTasks
#endif

public enum BackgroundTaskType: Equatable, Sendable {
  case processing(requiresNetworkConnectivity: Bool)
  case appRefresh
}

public struct BackgroundTaskRequest: Equatable, Sendable {
  public let identifier: String
  public let type: BackgroundTaskType
  public let earliestBeginDate: Date?

  public init(identifier: String, type: BackgroundTaskType, earliestBeginDate: Date?) {
    self.identifier = identifier
    self.type = type
    self.earliestBeginDate = earliestBeginDate
  }
}

public protocol BGTaskHandling: Sendable {
  func setExpirationHandler(_ handler: @escaping @Sendable () -> Void)
  func setTaskCompleted(success: Bool)
}

public protocol BGTaskScheduling: Sendable {
  @discardableResult
  func register(
    forTaskWithIdentifier identifier: String,
    using queue: DispatchQueue?,
    launchHandler: @escaping @Sendable (any BGTaskHandling) -> Void
  ) -> Bool

  func submitTaskRequest(
    _ taskRequest: BackgroundTaskRequest,
    completionHandler: @escaping @Sendable ((any Error)?) -> Void
  )

  func cancel(taskRequestWithIdentifier identifier: String)

  func getPendingTaskRequests(
    completionHandler: @escaping @Sendable ([BackgroundTaskRequest]) -> Void
  )
}

// The Mac has the framework but none of its scheduler.
#if os(iOS)
extension BackgroundTaskRequest {
  // The app submits only these two kinds of request.
  package init(_ request: BGTaskRequest) {
    let type: BackgroundTaskType
    if let processing = request as? BGProcessingTaskRequest {
      type = .processing(requiresNetworkConnectivity: processing.requiresNetworkConnectivity)
    } else {
      type = .appRefresh
    }
    self.init(
      identifier: request.identifier,
      type: type,
      earliestBeginDate: request.earliestBeginDate
    )
  }

  package func makeSystemRequest() -> BGTaskRequest {
    let request: BGTaskRequest
    switch type {
    case .processing(let requiresNetworkConnectivity):
      let processing = BGProcessingTaskRequest(identifier: identifier)
      processing.requiresNetworkConnectivity = requiresNetworkConnectivity
      processing.requiresExternalPower = false
      request = processing
    case .appRefresh:
      request = BGAppRefreshTaskRequest(identifier: identifier)
    }
    request.earliestBeginDate = earliestBeginDate
    return request
  }
}

// iOS lets any thread call a task, but BGTask doesn't declare Sendable.
private struct SystemBGTask: BGTaskHandling {
  nonisolated(unsafe) let task: BGTask

  func setExpirationHandler(_ handler: @escaping @Sendable () -> Void) {
    unsafe task.expirationHandler = handler
  }

  func setTaskCompleted(success: Bool) {
    unsafe task.setTaskCompleted(success: success)
  }
}

struct SystemBGTaskScheduler: BGTaskScheduling {
  @discardableResult
  func register(
    forTaskWithIdentifier identifier: String,
    using queue: DispatchQueue?,
    launchHandler: @escaping @Sendable (any BGTaskHandling) -> Void
  ) -> Bool {
    BGTaskScheduler.shared.register(
      forTaskWithIdentifier: identifier,
      using: queue,
      launchHandler: { launchHandler(SystemBGTask(task: $0)) }
    )
  }

  func submitTaskRequest(
    _ taskRequest: BackgroundTaskRequest,
    completionHandler: @escaping @Sendable ((any Error)?) -> Void
  ) {
    BGTaskScheduler.shared.submitTaskRequest(
      taskRequest.makeSystemRequest(),
      completionHandler: completionHandler
    )
  }

  func cancel(taskRequestWithIdentifier identifier: String) {
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
  }

  func getPendingTaskRequests(
    completionHandler: @escaping @Sendable ([BackgroundTaskRequest]) -> Void
  ) {
    BGTaskScheduler.shared.getPendingTaskRequests { requests in
      completionHandler(requests.map(BackgroundTaskRequest.init))
    }
  }
}
#endif
