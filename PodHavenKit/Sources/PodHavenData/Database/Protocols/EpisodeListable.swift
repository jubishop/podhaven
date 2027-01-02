// Copyright Justin Bishop, 2026

public import Foundation

public protocol EpisodeListable: EpisodeFoundational, Hashable {
  var feedURL: FeedURL { get }
  var image: URL { get }
  var podcastImage: URL { get }
  var hasEmbedding: Bool { get }
}

extension EpisodeListable {
  public var hasEmbedding: Bool { false }
}
