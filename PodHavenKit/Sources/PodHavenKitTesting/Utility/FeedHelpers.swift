// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
public import PodHavenData
public import Tagged

public enum FeedHelpers {
  // Fails fetches of `feedURL` as an unreachable host would. Saving an unsaved
  // episode first fetches its whole series and, when that fails, saves it alone.
  public static func failFetch(of feedURL: FeedURL) async {
    let session = Container.shared.fakePodcastFeedSession()
    await session.respond(to: feedURL.rawValue, error: URLError(.cannotFindHost))
  }
}
