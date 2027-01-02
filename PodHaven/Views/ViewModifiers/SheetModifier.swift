// Copyright Justin Bishop, 2027

import Logging
import PodHavenData
import PodHavenKit
import SwiftUI

extension View {
  func customSheet(
    _ config: Binding<SheetConfig?>,
    alert alertConfig: Binding<AlertConfig?>? = nil
  ) -> some View {
    keyboardSafe(config) { view, readyConfig in
      view.sheet(item: readyConfig) { sheetConfig in
        SheetContentView(config: config, sheetConfig: sheetConfig, alertConfig: alertConfig)
      }
    }
  }
}

private struct SheetContentView: View {
  private static let log = Log.as(LogSubsystem.App.sheet)

  @Binding var config: SheetConfig?

  let sheetConfig: SheetConfig
  let alertConfig: Binding<AlertConfig?>?

  var body: some View {
    content
      .onDisappear {
        // Recover if SwiftUI's binding-setter doesn't fire on dismissal.
        if config?.id == sheetConfig.id {
          Self.log.debug(
            """
            onDisappear: clearing stale config
              id: \(sheetConfig.id)
              userID: \(String(describing: sheetConfig.userID))
            """
          )
          config = nil
        }
      }
  }

  @ViewBuilder private var content: some View {
    if let alertConfig {
      sheetConfig.content
        .customAlert(alertConfig)
    } else {
      sheetConfig.content
    }
  }
}
