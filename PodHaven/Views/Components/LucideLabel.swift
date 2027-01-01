// Copyright Justin Bishop, 2026

import PodHavenData
import SwiftUI

// Icon + title for a list row; the icon scales with body text.
struct LucideLabel: View {
  let icon: LucideIcon
  let title: String

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 24
  @ScaledMetric(relativeTo: .body) private var wordSpacing: CGFloat = 5

  var body: some View {
    if dynamicTypeSize.isAccessibilitySize {
      FlowLayout(horizontalSpacing: wordSpacing, verticalSpacing: 0) {
        iconView
        WholeWords(title: title, minHeight: iconSize)
      }
      .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    } else {
      Label {
        Text(title)
      } icon: {
        iconView
      }
    }
  }

  private var iconView: some View {
    LucideIconView(icon: icon)
      .frame(width: iconSize, height: iconSize)
      .foregroundStyle(.primary)
  }
}
