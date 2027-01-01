// Copyright Justin Bishop, 2026

import Logging
import PodHavenKit
import SwiftUI
import WidgetKit

struct NowPlayingProvider: TimelineProvider {
  private static let log = Log.as(LogSubsystem.Widget.nowPlaying)

  func placeholder(in context: Context) -> NowPlayingEntry {
    .preview
  }

  func getSnapshot(in context: Context, completion: @escaping (NowPlayingEntry) -> Void) {
    Self.log.debug("getSnapshot called (isPreview=\(context.isPreview))")
    completion(makeEntry())
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingEntry>) -> Void) {
    recordTimelineRequest(in: context, log: Self.log)
    let entry = makeEntry()
    var entries = [entry]

    // Schedule a fallback entry for active states so the widget recovers
    // if the app is killed. During playback the app reloads the timeline
    // every 4 minutes via a heartbeat (free during an active audio
    // session), pushing this fallback forward indefinitely.
    let fallbackStatus = entry.playbackStatus.widgetFallback

    if let fallbackStatus {
      entries.append(
        NowPlayingEntry(
          date: Date().addingTimeInterval(300),
          episodeTitle: entry.episodeTitle,
          podcastTitle: entry.podcastTitle,
          pubDateFormatted: entry.pubDateFormatted,
          durationFormatted: entry.durationFormatted,
          playbackStatus: fallbackStatus,
          artwork: entry.artwork,
          skipForwardInterval: entry.skipForwardInterval,
          skipBackwardInterval: entry.skipBackwardInterval
        )
      )
    }

    let timeline = Timeline(entries: entries, policy: .after(Date().addingTimeInterval(1800)))
    completion(timeline)
  }

  private func makeEntry() -> NowPlayingEntry {
    let source = NowPlayingSource.read()
    switch source.content {
    case .loading(let loadingTitle):
      Self.log.debug("makeEntry: loading \(loadingTitle)")
      return NowPlayingEntry(
        date: Date(),
        episodeTitle: loadingTitle,
        podcastTitle: "",
        pubDateFormatted: "",
        durationFormatted: "",
        playbackStatus: source.playbackStatus,
        artwork: nil,
        skipForwardInterval: 0,
        skipBackwardInterval: 0
      )

    case .unavailable:
      Self.log.warning("makeEntry: no now-playing snapshot, returning loading fallback")
      return .loadingFallback

    case .nowPlaying(let nowPlaying):
      Self.log.debug(
        """
        makeEntry: \(nowPlaying.episodeTitle) \
        (\(source.playbackStatus)), \
        artwork=\(nowPlaying.artworkBase64 != nil)
        """
      )
      return NowPlayingEntry(
        date: Date(),
        episodeTitle: nowPlaying.episodeTitle,
        podcastTitle: nowPlaying.podcastTitle,
        pubDateFormatted: Date(timeIntervalSince1970: nowPlaying.pubDateTimestamp).usShort,
        durationFormatted: nowPlaying.durationSeconds.playbackTimeFormat,
        playbackStatus: source.playbackStatus,
        artwork: WidgetSnapshotReader.decodeArtwork(from: nowPlaying.artworkBase64),
        skipForwardInterval: source.skipForwardInterval,
        skipBackwardInterval: source.skipBackwardInterval
      )
    }
  }
}

struct NowPlayingWidget: Widget {
  let kind = WidgetInfo.nowPlayingKind

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: NowPlayingProvider()) { entry in
      NowPlayingWidgetView(entry: entry)
        .widgetURL(WidgetDeepLink.nowPlaying.url)
        .containerBackground(.fill.tertiary, for: .widget)
    }
    .configurationDisplayName("Now Playing")
    .description("See what's currently playing and control playback.")
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}
