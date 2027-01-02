// Copyright Justin Bishop, 2026

import GRDB
public import PodHavenData

// Reads a podcast with every full episode row, for tests asserting what writes
// stored. Production readers select only the columns they need.
extension Databasing {
  public func storedSeries(_ podcastID: Podcast.ID) async throws -> PodcastSeries? {
    try await storedSeries(Podcast.withID(podcastID))
  }

  public func storedSeries(_ feedURL: FeedURL) async throws -> PodcastSeries? {
    try await storedSeries(Podcast.filter(Podcast.Columns.feedURL == feedURL))
  }

  private func storedSeries(_ podcasts: QueryInterfaceRequest<Podcast>) async throws
    -> PodcastSeries?
  {
    try await db.read { db in
      try podcasts
        .including(all: Podcast.episodes)
        .asRequest(of: PodcastSeries.self)
        .fetchOne(db)
    }
  }
}
