// Copyright Justin Bishop, 2025

import Foundation
import PodHavenData
import PodHavenKit
import SwiftUI

struct PodcastGridView<Podcast: PodcastListable>: View {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  let podcast: Podcast
  private let isSelecting: Bool
  private let isSelected: Binding<Bool>

  init(
    podcast: Podcast,
    isSelecting: Bool = false,
    isSelected: Binding<Bool> = .constant(false)
  ) {
    self.podcast = podcast
    self.isSelecting = isSelecting
    self.isSelected = isSelected
  }

  var body: some View {
    VStack {
      SquareImage(image: podcast.image)
        .selectable(
          isSelecting: isSelecting,
          isSelected: isSelected
        )
      Text(podcast.title)
        .font(.caption)
        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}
