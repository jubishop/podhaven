// Copyright Justin Bishop, 2025

import Foundation
import NukeUI
import PodHavenKit
import SwiftUI

struct RemoteImageSource: SquareImageSource {
  let url: URL

  func body(
    draw: @escaping (Image?) -> SquareImageContent
  ) -> PipelinedLazyImage<SquareImageContent> {
    PipelinedLazyImage(url: url) { state in draw(state.image) }
  }
}

extension SquareImage where Source == RemoteImageSource {
  init(
    image: URL,
    cornerRadius: CGFloat = 8,
    size: CGFloat? = nil,
    placeholderIcon: AppIcon = .noImage
  ) {
    self.init(
      source: RemoteImageSource(url: image),
      cornerRadius: cornerRadius,
      size: size,
      placeholderIcon: placeholderIcon
    )
  }
}
