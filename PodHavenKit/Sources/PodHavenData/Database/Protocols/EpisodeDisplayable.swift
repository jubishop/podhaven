// Copyright Justin Bishop, 2025

public import Foundation

public protocol EpisodeDisplayable:
  EpisodeListable,
  Searchable,
  Sendable
{
  var podcastTitle: String { get }
  var description: String? { get }
  var queueDate: Date? { get }
}

extension EpisodeDisplayable {
  public var previouslyQueued: Bool { queueDate != nil }
  public var searchableString: String { "\(title) - \(description ?? "")" }
}
