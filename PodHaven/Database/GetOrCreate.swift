// Copyright Justin Bishop, 2027

import FactoryKit
import Foundation
import GRDB
import Logging
import PodHavenData
import PodHavenKit

// How a listed or unsaved model becomes its saved one. These are here rather than on the models in
// PodHavenData because they use the repo and the feed parser, which the package doesn't hold.

// MARK: - Podcasts

extension Podcast {
  static func getOrCreate(
    _ feedURL: FeedURL,
    iTunesID: ITunesPodcastID? = nil
  ) async throws -> Podcast {
    let repo = Container.shared.repo()

    if let existingPodcast = try await repo.podcast(feedURL, iTunesID: iTunesID) {
      return existingPodcast
    }

    // Podcast doesn't exist by our keys, parse feed to discover resolved URL
    let podcastFeed = try await PodcastFeed.parse(feedURL)

    // The parsed feed may have a different feedURL (redirect/itunes:new-feed-url).
    // Check if that resolved URL matches an existing podcast.
    if podcastFeed.updatedFeedURL != feedURL {
      if let existingPodcast = try await repo.podcast(
        podcastFeed.updatedFeedURL,
        iTunesID: iTunesID
      ) {
        if existingPodcast.iTunesID == nil, let iTunesID {
          try await repo.updateITunesID(existingPodcast.id, iTunesID: iTunesID)
        }
        return existingPodcast
      }
    }

    let podcastSeries = try await repo.insertSeries(
      try podcastFeed.toUnsavedSeries(iTunesID: iTunesID)
    )
    return podcastSeries.podcast
  }
}

extension UnsavedPodcast {
  func getOrCreatePodcast() async throws -> Podcast {
    try await Podcast.getOrCreate(feedURL, iTunesID: iTunesID)
  }
}

extension ListablePodcast {
  func getPodcast() async throws -> Podcast {
    let repo = Container.shared.repo()
    guard let podcast = try await repo.podcast(id) else {
      throw DatabaseError(message: "Podcast not found for ID \(id)")
    }
    return podcast
  }
}

extension SavedSearchResultPodcast {
  func getPodcast() async throws -> Podcast {
    try await savedPodcast.getPodcast()
  }
}

extension DisplayedPodcast {
  func getOrCreatePodcast() async throws -> Podcast {
    switch source {
    case .saved(let podcast):
      return podcast
    case .unsaved(let unsavedPodcast):
      return try await unsavedPodcast.getOrCreatePodcast()
    }
  }
}

extension ListedPodcast {
  func getOrCreatePodcast() async throws -> Podcast {
    switch source {
    case .saved(let podcast): return try await podcast.getPodcast()
    case .unsavedSearchResult(let podcast): return try await podcast.getOrCreatePodcast()
    case .savedSearchResult(let result): return try await result.getPodcast()
    }
  }
}

// MARK: - Episodes

extension UnsavedPodcastEpisode {
  private static let log = Log.as(LogSubsystem.Database.episode)

  // Materializes this unsaved episode into the database. When its podcast is new
  // to the database, the whole series is pulled from the feed and saved so a
  // podcast never lands holding only the acted-on episode. Falls back to saving
  // just this episode when the podcast already exists or the feed can't be
  // pulled, so the calling action always resolves to a real row.
  func getOrCreatePodcastEpisodeSavingSeries() async throws -> PodcastEpisode {
    let repo = Container.shared.repo()

    let alreadySaved =
      try await repo.podcast(unsavedPodcast.feedURL, iTunesID: unsavedPodcast.iTunesID) != nil
    guard !alreadySaved else { return try await repo.upsertPodcastEpisode(self) }

    let series: UnsavedPodcastSeries
    do {
      series = try await PodcastFeed.parse(unsavedPodcast.feedURL)
        .toUnsavedSeries(iTunesID: unsavedPodcast.iTunesID)
    } catch {
      Self.log.caughtError(
        "Pulling full series failed for \(unsavedPodcast.feedURL); saving lone episode",
        error,
        level: .info
      )
      return try await repo.upsertPodcastEpisode(self)
    }

    let podcastEpisodes = try await repo.upsertPodcastEpisodes(
      series.unsavedEpisodes.map {
        UnsavedPodcastEpisode(unsavedPodcast: series.unsavedPodcast, unsavedEpisode: $0)
      }
    )
    guard let match = podcastEpisodes.first(where: { $0.mediaGUID == mediaGUID })
    else {
      // The acted-on episode predates the pulled feed window, so persist it on
      // its own to guarantee the action resolves to a real row.
      Self.log.info(
        """
        Acted-on \(mediaGUID) absent from \(podcastEpisodes.count) pulled \
        \(unsavedPodcast.feedURL) episodes; saving lone episode
        """
      )
      return try await repo.upsertPodcastEpisode(self)
    }
    return match
  }
}

extension ListablePodcastEpisode {
  func getPodcastEpisode() async throws -> PodcastEpisode {
    guard let podcastEpisode = try await Container.shared.repo().podcastEpisode(id) else {
      throw EpisodeNotFoundError(episodeID: id)
    }
    return podcastEpisode
  }
}

extension DisplayedEpisode {
  func getOrCreatePodcastEpisode() async throws -> PodcastEpisode {
    switch source {
    case .saved(let podcastEpisode):
      return podcastEpisode
    case .unsaved(let unsavedPodcastEpisode):
      return try await unsavedPodcastEpisode.getOrCreatePodcastEpisodeSavingSeries()
    }
  }
}

extension ListedEpisode {
  func getOrCreatePodcastEpisode() async throws -> PodcastEpisode {
    switch source {
    case .saved(let episode): return try await episode.getPodcastEpisode()
    case .unsaved(let episode): return try await episode.getOrCreatePodcastEpisodeSavingSeries()
    }
  }
}
