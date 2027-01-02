// Copyright Justin Bishop, 2027

import FactoryKit
import GRDB
public import PodHavenData
public import Tagged

public enum QueueHelpers {
  // In queue order.
  public static var queuedEpisodes: [PodcastEpisode] {
    get async throws {
      try await Container.shared.repo().db
        .read { db in
          try Episode
            .all()
            .queued()
            .order(\.queueOrder.asc)
            .including(required: Episode.podcast)
            .asRequest(of: PodcastEpisode.self)
            .fetchAll(db)
        }
    }
  }

  public static var queuedEpisodeIDs: [Episode.ID] {
    get async throws { try await queuedEpisodes.map(\.id) }
  }
}
