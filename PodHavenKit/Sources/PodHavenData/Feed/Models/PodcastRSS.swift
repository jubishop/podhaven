// Copyright Justin Bishop, 2025

package import Foundation
import Logging
import PodHavenKit
import Tagged
import XMLCoder

package struct PodcastRSS: Decodable, Sendable {
  private static let log = Log.as(LogSubsystem.Feed.podcast)

  // MARK: - Static Parsing Methods

  @concurrent package static func parse(_ data: Data) async throws -> Podcast {
    let decoder = XMLDecoder()
    return try decoder.decode(PodcastRSS.self, from: data).channel
  }

  private static func url(from string: String?) -> URL? {
    guard let string else { return nil }
    return URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  // MARK: - Episode

  @dynamicMemberLookup package struct Episode: Decodable, Sendable {
    // MARK: - Attributes

    package struct TopLevelValues: Decodable, Sendable {
      package struct Enclosure: Decodable, Sendable {
        private let urlString: String?

        package var url: MediaURL? {
          guard let url = PodcastRSS.url(from: urlString) else { return nil }
          return MediaURL(url)
        }

        enum CodingKeys: String, CodingKey {
          case urlString = "url"
        }
      }
      package let title: String
      package let enclosure: Enclosure?
      private let guidString: String?
      let link: String?  // URL?
      package let description: String?
      let contentEncoded: String?
      let pubDateString: String?

      package var guid: GUID? {
        guard let guidString, !guidString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return GUID(guidString)
      }

      enum CodingKeys: String, CodingKey {
        case title, enclosure, link, description
        case guidString = "guid"
        case pubDateString = "pubDate"
        case contentEncoded = "content:encoded"
      }
    }
    private let values: TopLevelValues

    package struct ITunesNamespace: Decodable, Sendable {
      package struct Image: Decodable, Sendable {
        private let hrefString: String?

        package var href: URL? { PodcastRSS.url(from: hrefString) }

        enum CodingKeys: String, CodingKey {
          case hrefString = "href"
        }
      }
      package let image: Image?
      package let duration: String?
      package let summary: String?

      enum CodingKeys: String, CodingKey {
        case image = "itunes:image"
        case duration = "itunes:duration"
        case summary = "itunes:summary"
      }
    }
    package let iTunes: ITunesNamespace

    package struct PodcastNamespace: Decodable, Sendable {
      private struct ElementKey: CodingKey {
        let stringValue: String
        let intValue: Int?

        init?(stringValue: String) {
          self.stringValue = stringValue
          intValue = nil
        }

        init?(intValue: Int) {
          stringValue = String(intValue)
          self.intValue = intValue
        }
      }

      private struct DecodedTranscriptReference: Decodable {
        let value: PublisherTranscriptReference?

        init(from decoder: any Decoder) throws {
          do {
            value = try PublisherTranscriptReference(from: decoder)
          } catch {
            PodcastRSS.log.caughtError(
              "Ignoring malformed publisher transcript reference",
              error,
              level: .info
            )
            value = nil
          }
        }
      }

      package let transcripts: [PublisherTranscriptReference]

      package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: ElementKey.self)
        var decoded: [DecodedTranscriptReference] = []
        var decodedElementNames = Set<String>()
        for key in container.allKeys
        where key.stringValue.split(separator: ":").last == "transcript" {
          guard decodedElementNames.insert(key.stringValue).inserted else { continue }
          decoded.append(
            contentsOf: try container.decodeIfPresent(
              [DecodedTranscriptReference].self,
              forKey: key
            ) ?? []
          )
        }
        transcripts = decoded.compactMap(\.value)
      }
    }
    package let podcast: PodcastNamespace

    // MARK: - Convenience Getters

    package var description: String? {
      if let contentEncoded = values.contentEncoded, !contentEncoded.isEmpty {
        return contentEncoded
      }
      if let summary = iTunes.summary, !summary.isEmpty {
        return summary
      }
      return values.description
    }

    package var link: URL? {
      URL(string: values.link ?? "")
    }

    package var pubDate: Date? {
      guard let pubDateString = values.pubDateString else { return nil }
      return Date.parseFeedDate(pubDateString)
    }

    // MARK: - Meta

    package subscript<T>(dynamicMember keyPath: KeyPath<TopLevelValues, T>) -> T {
      values[keyPath: keyPath]
    }

    package init(from decoder: any Decoder) throws {
      values = try TopLevelValues(from: decoder)
      iTunes = try ITunesNamespace(from: decoder)
      podcast = try PodcastNamespace(from: decoder)
    }
  }

  // MARK: - Podcast

  @dynamicMemberLookup package struct Podcast: Decodable, Sendable {

    // MARK: - Attributes

    package struct TopLevelValues: Decodable, Sendable {
      struct AtomLink: Decodable, Sendable {
        private let hrefString: String?
        let rel: String?

        var href: URL? { PodcastRSS.url(from: hrefString) }

        enum CodingKeys: String, CodingKey {
          case hrefString = "href"
          case rel
        }
      }
      package let title: String
      package let description: String?
      let contentEncoded: String?
      let link: String?  // URL?
      let atomLinks: [AtomLink]
      let language: String?

      enum CodingKeys: String, CodingKey {
        case title, description, language, link
        case atomLinks = "atom:link"
        case contentEncoded = "content:encoded"
      }
    }
    private let values: TopLevelValues

    private enum ItemKey: String, CodingKey {
      case item
    }

    private enum ChannelImageKey: String, CodingKey {
      case image
    }

    private struct ChannelImage: Decodable {
      let url: String?
    }

    private struct DecodedEpisode: Decodable {
      let result: Result<Episode, any Error>

      init(from decoder: any Decoder) throws {
        result = Result { try Episode(from: decoder) }
      }
    }

    package struct DroppedItems: Sendable {
      package let count: Int
      package let total: Int
      package let firstError: any Error
    }

    package let episodes: [Episode]
    package let droppedItems: DroppedItems?
    package let image: URL

    package struct ITunesNamespace: Decodable, Sendable {
      package let image: Episode.ITunesNamespace.Image?
      private let newFeedURLString: String?
      package let summary: String?

      package var newFeedURL: FeedURL? {
        guard let url = PodcastRSS.url(from: newFeedURLString) else { return nil }
        return FeedURL(url)
      }

      enum CodingKeys: String, CodingKey {
        case image = "itunes:image"
        case newFeedURLString = "itunes:new-feed-url"
        case summary = "itunes:summary"
      }
    }
    package let iTunes: ITunesNamespace

    // MARK: - Convenience Getters

    package var description: String {
      if let contentEncoded = values.contentEncoded, !contentEncoded.isEmpty {
        return contentEncoded
      }
      if let summary = iTunes.summary, !summary.isEmpty {
        return summary
      }
      return values.description ?? ""
    }

    package var feedURL: FeedURL? {
      guard let url = values.atomLinks.filter({ $0.rel == "self" }).compactMap(\.href).first
      else { return nil }

      return FeedURL(url)
    }

    package var link: URL? {
      URL(string: values.link ?? "")
    }

    // MARK: - Meta

    package subscript<T>(dynamicMember keyPath: KeyPath<TopLevelValues, T>) -> T {
      values[keyPath: keyPath]
    }

    package init(from decoder: any Decoder) throws {
      values = try TopLevelValues(from: decoder)
      iTunes = try ITunesNamespace(from: decoder)

      if let href = iTunes.image?.href {
        image = href
      } else {
        let channelImage = try decoder.container(keyedBy: ChannelImageKey.self)
          .decodeIfPresent(ChannelImage.self, forKey: .image)
        guard let url = PodcastRSS.url(from: channelImage?.url)
        else {
          throw DecodingError.keyNotFound(
            ChannelImageKey.image,
            DecodingError.Context(
              codingPath: decoder.codingPath,
              debugDescription: "No itunes:image href or channel image url"
            )
          )
        }
        image = url
      }

      let items = try decoder.container(keyedBy: ItemKey.self)
        .decode([DecodedEpisode].self, forKey: .item)
      var episodes: [Episode] = []
      var failures: [any Error] = []
      for item in items {
        switch item.result {
        case .success(let episode): episodes.append(episode)
        case .failure(let error): failures.append(error)
        }
      }
      if let firstFailure = failures.first {
        guard !episodes.isEmpty else { throw firstFailure }
        droppedItems = DroppedItems(
          count: failures.count,
          total: items.count,
          firstError: firstFailure
        )
      } else {
        droppedItems = nil
      }
      self.episodes = episodes
    }
  }

  private let channel: Podcast
}
