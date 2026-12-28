// Copyright Justin Bishop, 2026

import SwiftUI

@available(iOS 27.1, *)
private struct ListMarginsModifier: ViewModifier {
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

  private var followsContainer: Bool {
    horizontalSizeClass == .regular || toolbarVerticalEdge != nil
  }

  func body(content: Content) -> some View {
    content
      .contentMargins(for: .container, edges: followsContainer ? .horizontal : [])
      .padding(.horizontal, followsContainer ? 0 : nil)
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
