// Copyright Justin Bishop, 2025

import Foundation
public import MediaPlayer
public import PodHavenData

public class FakeMPNowPlayingInfoCenter: MPNowPlayingInfoCenterable {
  public var nowPlayingInfo: [String: Any]?
  public var playbackState: MPNowPlayingPlaybackState = .unknown

  public nonisolated init() {}
}
