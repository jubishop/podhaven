// Copyright Justin Bishop, 2026

#if os(iOS)
public import Intents
public import PodHavenKit

public enum SiriTestIntent {
  public static func named(
    _ name: String?,
    type: INMediaItemType = .unknown,
    shuffled: Bool? = nil,
    album: String? = nil,
    artist: String? = nil,
    sortOrder: INMediaSortOrder = .unknown,
    queueLocation: INPlaybackQueueLocation = .unknown
  )
    -> INPlayMediaIntent
  {
    INPlayMediaIntent(
      mediaItems: nil,
      mediaContainer: nil,
      playShuffled: shuffled,
      playbackRepeatMode: .unknown,
      resumePlayback: nil,
      playbackQueueLocation: queueLocation,
      playbackSpeed: nil,
      mediaSearch: INMediaSearch(
        mediaType: type,
        sortOrder: sortOrder,
        mediaName: name,
        artistName: artist,
        albumName: album,
        genreNames: nil,
        moodNames: nil,
        releaseDate: nil,
        reference: .unknown,
        mediaIdentifier: nil
      )
    )
  }

  public static func resolved(_ entry: SiriCatalog.Entry) throws -> INPlayMediaIntent {
    INPlayMediaIntent(
      mediaItems: [try entry.mediaItem()],
      mediaContainer: nil,
      playShuffled: nil,
      playbackRepeatMode: .unknown,
      resumePlayback: nil,
      playbackQueueLocation: .unknown,
      playbackSpeed: nil,
      mediaSearch: nil
    )
  }
}
#endif
