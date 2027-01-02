// Copyright Justin Bishop, 2027

public import Tagged

// What the database deleted, for `PodcastDeleter` to clean up after.
public struct PodcastDeletion: Sendable {
  public let deletedCount: Int
  public let episodeIDs: Set<Episode.ID>
  // Those deleted whose file no other episode uses.
  public let cachedEpisodes: [CachedEpisode]
}
