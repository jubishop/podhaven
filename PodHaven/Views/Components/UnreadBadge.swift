// Copyright Justin Bishop, 2026

import PodHavenKit
import SwiftUI

struct UnreadBadge: View {
  let count: Int
  @ScaledMetric(relativeTo: .footnote) private var diameter: CGFloat = 20

  var body: some View {
    if count > 0 {
      Text(count >= 100 ? "99+" : "\(count)")
        .font(.footnote.weight(.semibold))
        .monospacedDigit()
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .frame(minWidth: diameter, minHeight: diameter)
        .background(.unreadBadge, in: Capsule())
    }
  }
}
