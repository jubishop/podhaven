// Copyright Justin Bishop, 2026

import FactoryKit
import PodHavenKit

struct NowPlayingSource {
  enum Content {
    case loading(String)
    case unavailable
    case nowPlaying(NowPlayingSnapshot.NowPlaying)
  }

  let playbackStatus: PlaybackStatus
  let skipForwardInterval: Int
  let skipBackwardInterval: Int
  let content: Content

  static func read() -> NowPlayingSource {
    let state = Container.shared.widgetState()
    state.$playbackStatus.refresh()
    state.$skipForwardInterval.refresh()
    state.$skipBackwardInterval.refresh()
    let playbackStatus = state.playbackStatus

    let content: Content
    if let loadingTitle = playbackStatus.loadingTitle {
      content = .loading(loadingTitle)
    } else if let nowPlaying = WidgetSnapshotReader.readNowPlaying()?.nowPlaying {
      content = .nowPlaying(nowPlaying)
    } else {
      content = .unavailable
    }

    return NowPlayingSource(
      playbackStatus: playbackStatus,
      skipForwardInterval: state.skipForwardInterval,
      skipBackwardInterval: state.skipBackwardInterval,
      content: content
    )
  }
}
