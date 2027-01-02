// Copyright Justin Bishop, 2027

public import FactoryKit
import Foundation
import Logging
import PodHavenKit

extension Container {
  public var podcastDeleter: Factory<PodcastDeleter> {
    Factory(self) { PodcastDeleter() }.scope(.cached)
  }
}

// Deletes podcasts with everything the app keeps for their episodes: a running transcription,
// downloads, playback, and cached files.
public struct PodcastDeleter: Sendable {
  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.transcriptionProcessor) private var transcriptionProcessor

  private var cacheFileStore: CacheFileStore { Container.shared.cacheFileStore() }

  private static let log = Log.as(LogSubsystem.Database.podcastDeleter)

  fileprivate init() {}

  @discardableResult
  public func delete(_ podcastIDs: [Podcast.ID]) async throws -> Int {
    let playManager = playManager
    let repo = repo
    let deletion = try await transcriptionProcessor.reconcileDeletion(
      resolvingEpisodeIDs: { try await repo.episodeIDs(inPodcasts: podcastIDs) },
      perform: { try await repo.deleteStoredPodcasts(podcastIDs) }
    )

    await cacheManager.cancelDownloads(for: deletion.episodeIDs)
    await playManager.removeDeletedEpisodes(deletion.episodeIDs)

    for episode in deletion.cachedEpisodes {
      if let url = episode.cachedURL {
        do {
          let disposition = try await cacheFileStore.removeFileIfUnreferenced(url)
          switch disposition {
          case .retained:
            Self.log.debug("Preserved referenced cached file at: \(url)")
          case .removed:
            Self.log.debug("Removed cached file at: \(url)")
          case .alreadyMissing:
            Self.log.debug(
              "Cached file already missing at \(url) for episode \(episode.toString)"
            )
          }
        } catch {
          Self.log.caughtError(
            "Failed to remove cached file at \(url) for episode \(episode.toString)",
            error
          )
        }
      }
    }

    return deletion.deletedCount
  }

  @discardableResult
  public func delete(_ podcastID: Podcast.ID) async throws -> Bool {
    try await delete([podcastID]) > 0
  }
}
