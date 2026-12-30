// Copyright Justin Bishop, 2026

import SwiftUI

struct TagCapsuleModifier: ViewModifier {
  let color: Color

  func body(content: Content) -> some View {
    content
      .font(.subheadline)
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .background(color.opacity(0.15))
      .clipShape(.chip)
  }
}

extension Shape where Self == RoundedRectangle {
  // Rounds one line of text like a capsule, but doesn't cut into text that wraps.
  static var chip: RoundedRectangle { RoundedRectangle(cornerRadius: 24) }
}

extension View {
  func tagCapsule(color: Color) -> some View {
    modifier(TagCapsuleModifier(color: color))
  }
}
