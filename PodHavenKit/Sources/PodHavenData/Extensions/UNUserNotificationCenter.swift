// Copyright Justin Bishop, 2025

import Foundation
public import UserNotifications

extension UNUserNotificationCenter: NotifyingCenter {
  public func authorizationStatus() async -> UNAuthorizationStatus {
    await notificationSettings().authorizationStatus
  }

  public func deliveredIdentifiers() async -> Set<String> {
    Set(await deliveredNotifications().map(\.request.identifier))
  }
}
