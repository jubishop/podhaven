// Copyright Justin Bishop, 2025

import FactoryKit
import PodHavenData
import PodHavenKit
import SwiftUI

struct SeekForwardButton: View {
  @Injected(\.userSettings) private var userSettings
  @State private var animationTrigger = false

  let action: () -> Void

  var body: some View {
    AppIcon.seekForward(Int(userSettings.skipForwardInterval))
      .imageButton {
        animationTrigger.toggle()
        action()
      }
      .symbolEffect(.rotate.clockwise, options: .speed(10.0), value: animationTrigger)
  }
}
