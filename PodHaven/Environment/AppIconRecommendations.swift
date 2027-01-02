// Copyright Justin Bishop, 2025

import PodHavenData
import PodHavenKit

extension AppIcon {
  static func rating(for rating: EpisodeRating?) -> AppIcon {
    switch rating {
    case .loved: .loveEpisode
    case .liked: .likeEpisode
    case .disliked: .dislikeEpisode
    case .notInterested: .notInterestedEpisode
    case nil: .rateEpisode
    }
  }

  static func recommendationReason(for reason: RecommendationReason) -> AppIcon {
    if reason == .similarToLiked { return .recommendationSimilar }
    if reason == .podcastAffinity { return .recommendationFromPodcast }
    if reason == .recentlyPublished { return .recommendationRecent }

    Assert.fatal("Unknown recommendation reason: \(reason.rawValue)")
  }
}
