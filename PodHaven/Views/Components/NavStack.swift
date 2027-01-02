// Copyright Justin Bishop, 2025

import FactoryKit
import PodHavenData
import SwiftUI

struct NavStack<Content: View>: View {
  @DynamicInjected(\.navigation) private var navigation

  @Bindable var manager: Navigation.PathManager
  let content: () -> Content

  init(
    manager: Navigation.PathManager,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.manager = manager
    self.content = content
  }

  var body: some View {
    NavigationStack(path: $manager.path) {
      content()
        .layoutLoopDetection(role: .root) { manager.path.count }
        .navigationDestination(for: Navigation.Destination.self) { destination in
          navigation.navigationDestination(for: destination)
            .layoutLoopDetection(role: .destination) { manager.path.count }
        }
    }
  }
}
