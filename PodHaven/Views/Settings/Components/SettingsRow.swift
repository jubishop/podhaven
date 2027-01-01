// Copyright Justin Bishop, 2025

import PodHavenKit
import SwiftUI

struct SettingsRow<Content: View>: View {
  let infoText: String
  var alignment: VerticalAlignment = .top
  @ViewBuilder let content: () -> Content

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  @State private var showPopover = false
  @State private var rowWidth: CGFloat = 0

  var body: some View {
    // Read in body so a width change rebuilds the popover content.
    let popoverWidth = rowWidth * 0.75

    // Rows stacked at accessibility sizes keep the help button beside the label.
    HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : alignment, spacing: 16) {
      content()
        .toggleStyle(.stackedAtAccessibilitySizes)
        .labeledContentStyle(.stackedAtAccessibilitySizes)
      AppIcon.aboutInfo
        .imageButton {
          showPopover.toggle()
        }
        .buttonStyle(.plain)  // Necessary to keep hit target from bleeding out of row
        .keyboardSafe($showPopover) { button, isPresented in
          button.popover(isPresented: isPresented) {
            ViewThatFits(in: .vertical) {
              helpText
              ScrollView { helpText }
                .scrollBounceBehavior(.basedOnSize)
            }
            .frame(idealWidth: popoverWidth)
            .multilineTextAlignment(.leading)
            .padding()
            .presentationCompactAdaptation(.popover)
          }
        }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .onGeometryChange(for: CGFloat.self) { geometry in
      geometry.size.width
    } action: { width in
      rowWidth = width
    }
  }

  private var helpText: some View {
    Text(infoText)
      .fixedSize(horizontal: false, vertical: true)
  }
}
