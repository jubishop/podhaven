// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import Foundation
import IdentifiedCollections
import PodHavenKitTesting
import Tagged

@testable import PodHaven

enum Create {
  static func unsavedEpisode(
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

  static func unsavedPodcast(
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

  static func podcast(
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
  ) async throws -> Podcast {
    try await Container.shared.repo()
      .insertSeries(
        UnsavedPodcastSeries(
          unsavedPodcast:
            try unsavedPodcast(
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
        )
      )
      .podcast
  }

  static func threePodcastEpisodes(
    _ one: UnsavedPodcastEpisode? = nil,
    _ two: UnsavedPodcastEpisode? = nil,
    _ three: UnsavedPodcastEpisode? = nil
  ) async throws -> (PodcastEpisode, PodcastEpisode, PodcastEpisode) {
    let repo = Container.shared.repo()
    let podcastSeriesOne = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try one?.unsavedPodcast ?? unsavedPodcast(),
        unsavedEpisodes: [try one?.unsavedEpisode ?? unsavedEpisode()]
      )
    )
    let podcastSeriesTwo = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try two?.unsavedPodcast ?? unsavedPodcast(),
        unsavedEpisodes: [try two?.unsavedEpisode ?? unsavedEpisode()]
      )
    )
    let podcastSeriesThree = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast:
          try three?.unsavedPodcast ?? unsavedPodcast(),
        unsavedEpisodes: [try three?.unsavedEpisode ?? unsavedEpisode()]
      )
    )

    return (
      PodcastEpisode(
        podcast: podcastSeriesOne.podcast,
        episode: podcastSeriesOne.episodes[0]
      ),
      PodcastEpisode(
        podcast: podcastSeriesTwo.podcast,
        episode: podcastSeriesTwo.episodes[0]
      ),
      PodcastEpisode(
        podcast: podcastSeriesThree.podcast,
        episode: podcastSeriesThree.episodes[0]
      )
    )
  }

  static func twoPodcastEpisodes(
    _ one: UnsavedPodcastEpisode? = nil,
    _ two: UnsavedPodcastEpisode? = nil
  )
    async throws -> (PodcastEpisode, PodcastEpisode)
  {
    let (one, two, _) = try await threePodcastEpisodes(one, two)
    return (one, two)
  }

  static func twoPodcastEpisodes(_ one: UnsavedEpisode, _ two: UnsavedEpisode? = nil) async throws
    -> (
      PodcastEpisode, PodcastEpisode
    )
  {
    let (one, two) = try await twoPodcastEpisodes(
      UnsavedPodcastEpisode(unsavedPodcast: try unsavedPodcast(), unsavedEpisode: one),
      UnsavedPodcastEpisode(
        unsavedPodcast: try unsavedPodcast(),
        unsavedEpisode: try two ?? unsavedEpisode()
      )
    )
    return (one, two)
  }

  static func podcastEpisode(_ one: UnsavedPodcastEpisode? = nil) async throws -> PodcastEpisode {
    let (one, _) = try await twoPodcastEpisodes(one)
    return one
  }

  static func podcastEpisode(_ one: UnsavedEpisode) async throws -> PodcastEpisode {
    try await podcastEpisode(
      UnsavedPodcastEpisode(unsavedPodcast: try unsavedPodcast(), unsavedEpisode: one)
    )
  }
}
