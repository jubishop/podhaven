// Copyright Justin Bishop, 2025

public import FactoryKit
public import Foundation

public typealias NotificationSequence =
  @Sendable (_ name: Notification.Name) -> any AsyncSequence<Notification, Never>

public protocol NotificationObserving: Sendable {
  @discardableResult
  func observe(
    _ name: Notification.Name,
    using action: @escaping @Sendable (Notification) -> Void
  ) -> any NSObjectProtocol
}

struct NotificationObserver: NotificationObserving {
  fileprivate init() {}

  @discardableResult
  func observe(
    _ name: Notification.Name,
    using action: @escaping @Sendable (Notification) -> Void
  ) -> any NSObjectProtocol {
    NotificationCenter.default.addObserver(
      forName: name,
      object: nil,
      queue: nil,
      using: action
    )
  }
}

extension Container {
  public var notifications: Factory<NotificationSequence> {
    Factory(self) { { name in NotificationCenter.default.notifications(named: name) } }
  }

  public var notificationObserver: Factory<any NotificationObserving> {
    Factory(self) { NotificationObserver() }.scope(.cached)
  }
}
