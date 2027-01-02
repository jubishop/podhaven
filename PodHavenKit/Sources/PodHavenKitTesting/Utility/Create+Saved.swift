// Copyright Justin Bishop, 2025

import FactoryKit
public import Foundation
import IdentifiedCollections
public import PodHavenData
public import Tagged

// Builds models and saves them in the test's database.
extension Create {
  public static func podcast(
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

  public static func threePodcastEpisodes(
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

  public static func twoPodcastEpisodes(
    _ one: UnsavedPodcastEpisode? = nil,
    _ two: UnsavedPodcastEpisode? = nil
  )
    async throws -> (PodcastEpisode, PodcastEpisode)
  {
    let (one, two, _) = try await threePodcastEpisodes(one, two)
    return (one, two)
  }

  public static func twoPodcastEpisodes(_ one: UnsavedEpisode, _ two: UnsavedEpisode? = nil)
    async throws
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

  public static func podcastEpisode(_ one: UnsavedPodcastEpisode? = nil) async throws
    -> PodcastEpisode
  {
    let (one, _) = try await twoPodcastEpisodes(one)
    return one
  }

  public static func podcastEpisode(_ one: UnsavedEpisode) async throws -> PodcastEpisode {
    try await podcastEpisode(
      UnsavedPodcastEpisode(unsavedPodcast: try unsavedPodcast(), unsavedEpisode: one)
    )
  }
}
