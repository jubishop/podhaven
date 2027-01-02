// Copyright Justin Bishop, 2025

import Foundation
public import MediaPlayer

@PlayActor
public protocol MPNowPlayingInfoCenterable {
  var nowPlayingInfo: [String: Any]? { get set }
  var playbackState: MPNowPlayingPlaybackState { get set }
}
