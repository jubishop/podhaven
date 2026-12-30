// Copyright Justin Bishop, 2026

import SwiftUI

// A title's words as separate views for a FlowLayout to arrange. Text hyphenates a word too long
// for its line, while these shrink first, and wrap only when their smallest size doesn't fit.
struct WholeWords: View {
  private static let sizes = DynamicTypeSize.allCases.filter(\.isAccessibilitySize).reversed()

  let title: String
  var minHeight: CGFloat?

  var body: some View {
    let words = title.split(separator: " ")

    ForEach(words.indices, id: \.self) { index in
      let word = Text(words[index])
      ViewThatFits(in: .horizontal) {
        ForEach(Self.sizes, id: \.self) { size in
          word.dynamicTypeSize(...size)
        }
        word
      }
      .frame(minHeight: minHeight)
    }
  }
}
