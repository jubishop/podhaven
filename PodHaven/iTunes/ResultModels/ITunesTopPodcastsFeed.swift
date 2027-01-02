// Copyright Justin Bishop, 2025

import Foundation
import PodHavenData
import Tagged

struct ITunesTopPodcastsFeed: Decodable, Sendable {
  var podcastIDs: [ITunesPodcastID] { feed.podcastIDs }

  private struct Feed: Decodable, Sendable {
    var podcastIDs: [ITunesPodcastID] { entries.compactMap(\.podcastID) }

    private struct Entry: Decodable, Sendable {
      var podcastID: ITunesPodcastID? {
        guard let id = Int(id.attributes.imId)
        else { return nil }

        return ITunesPodcastID(rawValue: id)
      }

      private let id: Identifier

      struct Identifier: Decodable, Sendable {
        let attributes: Attributes

        struct Attributes: Decodable, Sendable {
          let imId: String

          private enum CodingKeys: String, CodingKey {
            case imId = "im:id"
          }
        }
      }
    }

    private let entries: [Entry]
    private enum CodingKeys: String, CodingKey {
      case entries = "entry"
    }
  }

  private let feed: Feed
}
