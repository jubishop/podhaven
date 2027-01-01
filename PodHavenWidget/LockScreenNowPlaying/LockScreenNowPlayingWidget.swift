// Copyright Justin Bishop, 2026

import Logging
import PodHavenKit
import SwiftUI
import WidgetKit

struct LockScreenNowPlayingProvider: TimelineProvider {
  private static let log = Log.as(LogSubsystem.Widget.lockScreenNowPlaying)

  func placeholder(in context: Context) -> LockScreenNowPlayingEntry {
    .preview
  }

  func getSnapshot(in context: Context, completion: @escaping (LockScreenNowPlayingEntry) -> Void) {
    Self.log.debug("getSnapshot called (isPreview=\(context.isPreview))")
    completion(makeEntry())
  }

  func getTimeline(
    in context: Context,
    completion: @escaping (Timeline<LockScreenNowPlayingEntry>) -> Void
  ) {
    recordTimelineRequest(in: context, log: Self.log)
    let entry = makeEntry()
    let timeline = Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(1800)))
    completion(timeline)
  }

  private func makeEntry() -> LockScreenNowPlayingEntry {
    let source = NowPlayingSource.read()
    switch source.content {
    case .loading:
      Self.log.debug("makeEntry: loading")
      return LockScreenNowPlayingEntry(
        date: Date(),
        episodeTitle: "",
        podcastTitle: "",
        playbackStatus: source.playbackStatus
      )

    case .unavailable:
      Self.log.warning("makeEntry: no now-playing snapshot, returning loading fallback")
      return .loadingFallback

    case .nowPlaying(let nowPlaying):
      Self.log.debug("makeEntry: \(nowPlaying.episodeTitle) (\(source.playbackStatus))")
      return LockScreenNowPlayingEntry(
        date: Date(),
        episodeTitle: nowPlaying.episodeTitle,
        podcastTitle: nowPlaying.podcastTitle,
        playbackStatus: source.playbackStatus
      )
    }
  }
}

struct LockScreenNowPlayingWidget: Widget {
  let kind = WidgetInfo.lockScreenNowPlayingKind

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: LockScreenNowPlayingProvider()) { entry in
      LockScreenNowPlayingWidgetView(entry: entry)
        .containerBackground(.fill.tertiary, for: .widget)
    }
    .configurationDisplayName("Now Playing")
    .description("Pause or play the current episode from your Lock Screen.")
    .supportedFamilies([.accessoryCircular, .accessoryRectangular])
  }
}
