// Copyright Justin Bishop, 2025

public import AVFoundation
import Foundation

extension AVPlayerItem: AVPlayableItem {
  public nonisolated func observeStatus(
    options: NSKeyValueObservingOptions,
    changeHandler: @Sendable @escaping (AVPlayerItem.Status, (any Error)?) -> Void
  ) -> NSKeyValueObservation {
    observe(\.status, options: options) { playerItem, _ in
      changeHandler(playerItem.status, playerItem.error)
    }
  }
}
