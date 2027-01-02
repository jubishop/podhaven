// Copyright Justin Bishop, 2025

public import UserNotifications

public protocol NotifyingCenter: Sendable {
  func add(_ request: UNNotificationRequest) async throws
  func authorizationStatus() async -> UNAuthorizationStatus
  func deliveredIdentifiers() async -> Set<String>
  func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
}
