// Copyright Justin Bishop, 2025

public import AVFoundation
import Foundation

@MainActor public struct EpisodeAsset {
  private let playerItemFactory: @MainActor () -> any AVPlayableItem
  public var cacheContent: CachedAudioContent?
  public let isPlayable: Bool
  public let duration: CMTime?

  public init(
    isPlayable: Bool,
    duration: CMTime,
    playerItemFactory: @escaping @MainActor () -> any AVPlayableItem
  ) {
    self.isPlayable = isPlayable
    self.duration = duration.ifKnown
    self.playerItemFactory = playerItemFactory
  }

  public func playerItem() -> any AVPlayableItem {
    playerItemFactory()
  }
}
