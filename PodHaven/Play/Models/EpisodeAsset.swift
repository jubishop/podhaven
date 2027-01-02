// Copyright Justin Bishop, 2025

import AVFoundation
import Foundation
import PodHavenData

@MainActor struct EpisodeAsset {
  private let playerItemFactory: @MainActor () -> any AVPlayableItem
  var cacheContent: CachedAudioContent?
  let isPlayable: Bool
  let duration: CMTime?

  init(
    isPlayable: Bool,
    duration: CMTime,
    playerItemFactory: @escaping @MainActor () -> any AVPlayableItem
  ) {
    self.isPlayable = isPlayable
    self.duration = duration.ifKnown
    self.playerItemFactory = playerItemFactory
  }

  func playerItem() -> any AVPlayableItem {
    playerItemFactory()
  }
}
