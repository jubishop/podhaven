// Copyright Justin Bishop, 2025

public import FactoryKit
public import Foundation
public import PodHavenData
import PodHavenKit
public import UserNotifications

extension Container {
  public var fakeUserNotificationCenter: Factory<FakeUserNotificationCenter> {
    Factory(self) { FakeUserNotificationCenter() }.scope(.cached)
  }
}

public struct RecordedNotificationRequest: Sendable {
  public let identifier: String
  public let title: String
  public let body: String
  public let hasSound: Bool
  public let urlString: String?
  public let attachmentURLs: [URL]

  init(from request: UNNotificationRequest) {
    self.identifier = request.identifier
    self.title = request.content.title
    self.body = request.content.body
    self.hasSound = request.content.sound != nil
    self.urlString = request.content.userInfo["url"] as? String
    self.attachmentURLs = request.content.attachments.map(\.url)
  }
}

public struct FakeUserNotificationCenter: NotifyingCenter {
  public let authorizationStatusHold = CallHold()
  // Parks an added request's caller after the system has delivered it.
  public let deliveryHold = CallHold()

  private let _authorizationStatus = ThreadSafe<UNAuthorizationStatus>(.authorized)
  private let _requestAuthorizationResult = ThreadSafe<Bool>(true)
  private let _requestAuthorizationError = ThreadSafe<(any Error)?>(nil)
  private let _addError = ThreadSafe<(any Error)?>(nil)

  private let _addedRequests = ThreadSafe<[RecordedNotificationRequest]>([])
  private let _deliveredIdentifiers = ThreadSafe<Set<String>>([])
  private let _requestAuthorizationCalls = ThreadSafe<[UNAuthorizationOptions]>([])

  // MARK: - Public Protocol Methods

  public func add(_ request: UNNotificationRequest) async throws {
    let recorded = RecordedNotificationRequest(from: request)
    _addedRequests { $0.append(recorded) }
    if let error = _addError() {
      throw error
    }
    _deliveredIdentifiers { _ = $0.insert(recorded.identifier) }
    await deliveryHold.park()
  }

  public func deliveredIdentifiers() async -> Set<String> {
    _deliveredIdentifiers()
  }

  // A held answer is as old as its request, as a slow one from iOS can be.
  public func authorizationStatus() async -> UNAuthorizationStatus {
    let status = _authorizationStatus()
    await authorizationStatusHold.park()
    return status
  }

  public func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
    _requestAuthorizationCalls { $0.append(options) }
    if let error = _requestAuthorizationError() {
      throw error
    }
    return _requestAuthorizationResult()
  }

  // MARK: - Getters

  public var addedRequests: [RecordedNotificationRequest] { _addedRequests() }
  public var requestAuthorizationCalls: [UNAuthorizationOptions] { _requestAuthorizationCalls() }

  // MARK: - Setters

  public func setAuthorizationStatus(_ status: UNAuthorizationStatus) {
    _authorizationStatus(status)
  }

  public func setRequestAuthorizationResult(_ result: Bool) {
    _requestAuthorizationResult(result)
  }

  public func setRequestAuthorizationError(_ error: (any Error)?) {
    _requestAuthorizationError { $0 = error }
  }

  public func setAddError(_ error: (any Error)?) {
    _addError { $0 = error }
  }

  // As when the user clears Notification Center.
  public func clearDelivered() {
    _deliveredIdentifiers([])
  }
}
