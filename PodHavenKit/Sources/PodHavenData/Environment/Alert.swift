// Copyright Justin Bishop, 2025

public import FactoryKit
public import SwiftUI

extension Container {
  @MainActor public var alert: Factory<Alert> {
    Factory(self) { Alert() }.scope(.cached)
  }
}

@Observable @MainActor public class Alert {
  public var config: AlertConfig?

  fileprivate init() {}

  // MARK: - Public Alert Presentation

  public func callAsFunction<Actions: View, Message: View>(
    title: String = "Error",
    @ViewBuilder message: @escaping () -> Message,
    @ViewBuilder actions: @escaping () -> Actions = { Button("Ok") {} }
  ) {
    config = AlertConfig(title: title, actions: actions, message: message)
  }

  public func callAsFunction<Actions: View>(
    title: String = "Error",
    _ message: String,
    @ViewBuilder actions: @escaping () -> Actions = { Button("Ok") {} },
  ) {
    self(title: title, message: { Text(message) }, actions: actions)
  }

  // MARK: - Private Helpers
}

@Observable @MainActor public class AlertConfig: Identifiable {
  public let title: String
  public let actions: AnyView
  public let message: AnyView

  init<Actions: View, Message: View>(
    title: String = "Error",
    @ViewBuilder actions: @escaping () -> Actions = { Button("Ok") {} },
    @ViewBuilder message: @escaping () -> Message
  ) {
    self.title = title
    self.actions = AnyView(actions())
    self.message = AnyView(message())
  }
}
