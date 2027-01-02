// Copyright Justin Bishop, 2027

public import CoreMedia
public import Foundation
public import PodHavenData
public import Tagged

// Builds models with defaults for the fields a test leaves out.
public enum Create {
  public static func unsavedEpisode(
    podcastId: Podcast.ID? = nil,
    guid: GUID = GUID(String.random()),
    mediaURL: MediaURL = MediaURL(URL.valid()),
    title: String = String.random(),
    pubDate: Date? = Date(),
    duration: CMTime? = nil,
    description: String? = nil,
    link: URL? = nil,
    image: URL? = nil,
    finishDate: Date? = nil,
    currentTime: CMTime? = nil,
    maxPlaybackTime: CMTime? = nil,
    queueOrder: Int? = nil,
    queueDate: Date? = nil,
    cachedFilename: String? = nil,
    saveInCache: Bool = false,
    rating: EpisodeRating? = nil,
    ratingDate: Date? = nil,
    transcript: String? = nil,
    publisherTranscriptReferences: [PublisherTranscriptReference] = []
  ) throws -> UnsavedEpisode {
    try UnsavedEpisode(
      podcastId: podcastId,
      guid: guid,
      mediaURL: mediaURL,
      title: title,
      pubDate: pubDate,
      duration: duration,
      description: description,
      link: link,
      image: image,
      finishDate: finishDate,
      currentTime: currentTime,
      maxPlaybackTime: maxPlaybackTime,
      queueOrder: queueOrder,
      queueDate: queueDate,
      cachedFilename: cachedFilename,
      saveInCache: saveInCache,
      rating: rating,
      ratingDate: ratingDate,
      transcript: transcript,
      publisherTranscriptReferences: publisherTranscriptReferences
    )
  }

  public static func unsavedPodcast(
    feedURL: FeedURL = FeedURL(URL.valid()),
    iTunesID: ITunesPodcastID? = nil,
    title: String = String.random(),
    image: URL = URL.valid(),
    description: String = String.random(),
    link: URL? = nil,
    lastUpdate: Date? = nil,
    subscriptionDate: Date? = nil,
    defaultPlaybackRate: Double? = nil,
    silenceMode: SilenceMode? = nil,
    quietAudioProtection: QuietAudioProtection? = nil,
    queueAllEpisodes: QueueAllEpisodes = .never,
    autoQueueLimit: Int? = nil,
    cacheAllEpisodes: CacheAllEpisodes = .never,
    alwaysTranscribeNewEpisodes: Bool = false,
    notifyNewEpisodes: Bool = false,
    freshnessCadence: FreshnessCadence? = nil
  ) throws -> UnsavedPodcast {
    try UnsavedPodcast(
      feedURL: feedURL,
      iTunesID: iTunesID,
      title: title,
      image: image,
      description: description,
      link: link,
      lastUpdate: lastUpdate,
      subscriptionDate: subscriptionDate,
      defaultPlaybackRate: defaultPlaybackRate,
      silenceMode: silenceMode,
      quietAudioProtection: quietAudioProtection,
      queueAllEpisodes: queueAllEpisodes,
      autoQueueLimit: autoQueueLimit,
      cacheAllEpisodes: cacheAllEpisodes,
      alwaysTranscribeNewEpisodes: alwaysTranscribeNewEpisodes,
      notifyNewEpisodes: notifyNewEpisodes,
      freshnessCadence: freshnessCadence
    )
  }
}
