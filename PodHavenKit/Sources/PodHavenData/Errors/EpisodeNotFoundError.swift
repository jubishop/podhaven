// Copyright Justin Bishop, 2026

public import Foundation

public struct EpisodeNotFoundError: Error, LocalizedError, Sendable {
  let episodeID: Episode.ID

  public init(episodeID: Episode.ID) {
    self.episodeID = episodeID
  }

  public var errorDescription: String? {
    "This episode is no longer available."
  }
}
