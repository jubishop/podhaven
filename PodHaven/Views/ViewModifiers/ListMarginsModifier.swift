// Copyright Justin Bishop, 2026

import SwiftUI

// Pads by the container's margins because the contentMargins(for:) modifier measures its content
// before insetting it, so content that wraps would outgrow the height it reported.
@available(iOS 27.1, *)
private struct ListMarginsModifier: ViewModifier {
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

  @State private var containerMargins: EdgeInsets?

  private var margins: EdgeInsets? {
    horizontalSizeClass == .regular || toolbarVerticalEdge != nil ? containerMargins : nil
  }

  func body(content: Content) -> some View {
    content
      .padding(.leading, margins?.leading)
      .padding(.trailing, margins?.trailing)
      .onGeometryChange(for: EdgeInsets.self) { geometry in
        geometry.contentMargins(for: .container, edges: .horizontal)
      } action: { newMargins in
        containerMargins = newMargins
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
