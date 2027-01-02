// Copyright Justin Bishop, 2027

import PodHavenData
import SwiftUI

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
