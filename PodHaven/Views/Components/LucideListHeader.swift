// Copyright Justin Bishop, 2026

import PodHavenData
import SwiftUI

// Title header pinned above a list via .safeAreaInset(edge: .top); gives the icon and
// title the room the inline nav bar can't. The glass effect lets list rows scroll
// translucently underneath, matching the now-playing header in Up Next.
struct LucideListHeader: View {
  let icon: LucideIcon
  let title: String

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @ScaledMetric(relativeTo: .title3) private var iconSize: CGFloat = 22
  @ScaledMetric(relativeTo: .title3) private var wordSpacing: CGFloat = 5

  var body: some View {
    HStack(spacing: 8) {
      LucideIconView(icon: icon)
        .frame(width: iconSize, height: iconSize)
        .foregroundStyle(.primary)
      titleText
        .font(.title3.weight(.semibold))
      Spacer(minLength: 0)
    }
    .padding(.horizontal)
    .padding(.vertical, 8)
    .glassEffect(in: RoundedRectangle(cornerRadius: 12))
    .listMargins()
  }

  @ViewBuilder
  private var titleText: some View {
    if dynamicTypeSize.isAccessibilitySize {
      FlowLayout(horizontalSpacing: wordSpacing, verticalSpacing: 0) {
        WholeWords(title: title)
      }
    } else {
      Text(title)
    }
  }
}
