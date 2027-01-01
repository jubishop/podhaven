// Copyright Justin Bishop, 2026

import PodHavenKit
import SwiftUI

// A list section whose title keeps its contrast, unlike the gray that `Section(_:content:)` gives it.
struct TitledSection<Content: View>: View {
  let title: LocalizedStringKey
  @ViewBuilder let content: () -> Content

  init(_ title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
    self.title = title
    self.content = content
  }

  var body: some View {
    Section {
      content()
    } header: {
      Text(title)
        .foregroundStyle(.muted)
    }
  }
}
