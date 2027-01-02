// Copyright Justin Bishop, 2027

import AVFoundation
public import CoreMedia
public import FactoryKit
public import Foundation

// What the cache checks in a downloaded file before it keeps the file.
public struct DownloadedAudio: Sendable {
  public let isPlayable: Bool
  public let duration: CMTime?

  public init(isPlayable: Bool, duration: CMTime) {
    self.isPlayable = isPlayable
    self.duration = duration.ifKnown
  }

  @concurrent package static func load(from url: URL) async throws -> Self {
    let (isPlayable, duration) = try await AVURLAsset(url: url).load(.isPlayable, .duration)
    return Self(isPlayable: isPlayable, duration: duration)
  }
}

extension Container {
  public var loadDownloadedAudio: Factory<@concurrent (_ url: URL) async throws -> DownloadedAudio>
  {
    Factory(self) { DownloadedAudio.load }
  }
}
