// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import PodHavenKit
import PodHavenKitTesting
import UserNotifications

@testable import PodHaven

extension Container {
  var fakeUserNotificationCenter: Factory<FakeUserNotificationCenter> {
    Factory(self) { FakeUserNotificationCenter() }.scope(.cached)
  }
}

struct RecordedNotificationRequest: Sendable {
  let identifier: String
  let title: String
  let body: String
  let hasSound: Bool
  let urlString: String?
  let attachmentURLs: [URL]

  init(from request: UNNotificationRequest) {
    self.identifier = request.identifier
    self.title = request.content.title
    self.body = request.content.body
    self.hasSound = request.content.sound != nil
    self.urlString = request.content.userInfo["url"] as? String
    self.attachmentURLs = request.content.attachments.map(\.url)
  }
}

struct FakeUserNotificationCenter: NotifyingCenter {
  let authorizationStatusHold = CallHold()
  // Parks an added request's caller after the system has delivered it.
  let deliveryHold = CallHold()

  private let _authorizationStatus = ThreadSafe<UNAuthorizationStatus>(.authorized)
  private let _requestAuthorizationResult = ThreadSafe<Bool>(true)
  private let _requestAuthorizationError = ThreadSafe<(any Error)?>(nil)
  private let _addError = ThreadSafe<(any Error)?>(nil)

  private let _addedRequests = ThreadSafe<[RecordedNotificationRequest]>([])
  private let _deliveredIdentifiers = ThreadSafe<Set<String>>([])
  private let _requestAuthorizationCalls = ThreadSafe<[UNAuthorizationOptions]>([])

  // MARK: - Public Protocol Methods

  func add(_ request: UNNotificationRequest) async throws {
    let recorded = RecordedNotificationRequest(from: request)
    _addedRequests { $0.append(recorded) }
    if let error = _addError() {
      throw error
    }
    _deliveredIdentifiers { _ = $0.insert(recorded.identifier) }
    await deliveryHold.park()
  }

  func deliveredIdentifiers() async -> Set<String> {
    _deliveredIdentifiers()
  }

  // A held answer is as old as its request, as a slow one from iOS can be.
  func authorizationStatus() async -> UNAuthorizationStatus {
    let status = _authorizationStatus()
    await authorizationStatusHold.park()
    return status
  }

  func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
    _requestAuthorizationCalls { $0.append(options) }
    if let error = _requestAuthorizationError() {
      throw error
    }
    return _requestAuthorizationResult()
  }

  // MARK: - Getters

  var addedRequests: [RecordedNotificationRequest] { _addedRequests() }
  var requestAuthorizationCalls: [UNAuthorizationOptions] { _requestAuthorizationCalls() }

  // MARK: - Setters

  func setAuthorizationStatus(_ status: UNAuthorizationStatus) {
    _authorizationStatus(status)
  }

  func setRequestAuthorizationResult(_ result: Bool) {
    _requestAuthorizationResult(result)
  }

  func setRequestAuthorizationError(_ error: (any Error)?) {
    _requestAuthorizationError { $0 = error }
  }

  func setAddError(_ error: (any Error)?) {
    _addError { $0 = error }
  }

  func clearAllCalls() {
    _addedRequests { $0.removeAll() }
    _requestAuthorizationCalls { $0.removeAll() }
  }
}
