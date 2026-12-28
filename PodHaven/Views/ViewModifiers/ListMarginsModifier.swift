// Copyright Justin Bishop, 2026

import SwiftUI

@available(iOS 27.1, *)
private struct ListMarginsModifier: ViewModifier {
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

  func body(content: Content) -> some View {
    if horizontalSizeClass == .regular || toolbarVerticalEdge != nil {
      content.contentMargins(for: .container, edges: .horizontal)
    } else {
      content.padding(.horizontal)
    }
  }
}

extension View {
  // Lines a view up with a List's edges, which sit at uneven margins beside a vertical toolbar.
  @ViewBuilder
  func listMargins() -> some View {
    if #available(iOS 27.1, *) {
      modifier(ListMarginsModifier())
    } else {
      padding(.horizontal)
    }
  }
}
