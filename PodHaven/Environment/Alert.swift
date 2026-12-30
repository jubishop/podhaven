// Copyright Justin Bishop, 2025

import FactoryKit
import OSLog
import SwiftUI

extension Container {
  @MainActor var alert: Factory<Alert> {
    Factory(self) { Alert() }.scope(.cached)
  }
}

@Observable @MainActor class Alert {
  var config: AlertConfig?

  fileprivate init() {}

  // MARK: - Public Alert Presentation

  func callAsFunction<Actions: View, Message: View>(
    title: String = "Error",
    @ViewBuilder message: @escaping () -> Message,
    @ViewBuilder actions: @escaping () -> Actions = { Button("Ok") {} }
  ) {
    config = AlertConfig(title: title, actions: actions, message: message)
  }

  func callAsFunction<Actions: View>(
    title: String = "Error",
    _ message: String,
    @ViewBuilder actions: @escaping () -> Actions = { Button("Ok") {} },
  ) {
    self(title: title, message: { Text(message) }, actions: actions)
  }

  // MARK: - Private Helpers
}

@Observable @MainActor class AlertConfig: Identifiable {
  let title: String
  let actions: AnyView
  let message: AnyView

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

extension View {
  func customAlert(_ config: Binding<AlertConfig?>, isEnabled: Bool = true) -> some View {
    let enabledConfig = Binding(
      get: { isEnabled ? config.wrappedValue : nil },
      set: { if isEnabled { config.wrappedValue = $0 } }
    )
    return keyboardSafe(enabledConfig) { view, config in
      view.alert(
        config.wrappedValue?.title ?? "Error",
        isPresented: Binding(
          get: { config.wrappedValue != nil },
          set: { if !$0 { config.wrappedValue = nil } }
        ),
        actions: { config.wrappedValue?.actions },
        message: { config.wrappedValue?.message }
      )
    }
  }
}
