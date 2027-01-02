// Copyright Justin Bishop, 2025

import FactoryKit
public import Foundation
import Logging
import PodHavenKit
public import SwiftUI
public import Tagged
public import UniformTypeIdentifiers
import XMLCoder

package enum PodcastOPMLError: Error, LocalizedError, Sendable {
  case tooDeeplyNested

  package var errorDescription: String? {
    switch self {
    case .tooDeeplyNested:
      return "This OPML file has too many nested folders to import."
    }
  }
}

public struct PodcastOPML: Codable, Sendable {
  private static let log = Log.as(LogSubsystem.Feed.opml)

  public static let contentType = UTType(importedAs: "public.opml", conformingTo: .xml)

  // MARK: - Import Methods

  // `onParseFailure` gets the data of a file that was read but didn't parse, before this throws.
  public static func parse(
    _ url: URL,
    onParseFailure: (_ error: any Error, _ data: Data) -> Void
  ) async throws -> PodcastOPML {
    log.debug("Parsing url: \(url)")
    guard url.isFileURL else { throw RemoteOPMLError() }

    let fileManager = Container.shared.fileManager()
    let byteLimit = ShareExtensionContract.opmlByteLimit
    guard try fileManager.fileSize(for: url) <= byteLimit
    else { throw OPMLFileTooLargeError(byteLimit: byteLimit, fileName: url.lastPathComponent) }

    let data = try await fileManager.readData(from: url)
    do {
      return try await parse(data)
    } catch {
      onParseFailure(error, data)
      throw error
    }
  }

  @concurrent package static func parse(_ data: Data) async throws -> PodcastOPML {
    log.debug("Parsing data of size: \(data.count)")
    let depthLimiter = NestingDepthLimiter(maximumDepth: maximumNestingDepth)
    let parser = XMLParser(data: data)
    unsafe parser.delegate = depthLimiter
    parser.parse()
    guard depthLimiter.deepestDepth <= maximumNestingDepth
    else { throw PodcastOPMLError.tooDeeplyNested }

    let decoder = XMLDecoder()
    return try decoder.decode(PodcastOPML.self, from: data)
  }

  @concurrent public static func isOPML(_ data: Data) async -> Bool {
    let detector = RootElementDetector()
    let parser = XMLParser(data: data)
    unsafe parser.delegate = detector
    parser.parse()
    return detector.rootElementName?.lowercased() == "opml"
  }

  private final class RootElementDetector: NSObject, XMLParserDelegate {
    private(set) var rootElementName: String?

    func parser(
      _ parser: XMLParser,
      didStartElement elementName: String,
      namespaceURI: String?,
      qualifiedName qName: String?,
      attributes attributeDict: [String: String] = [:]
    ) {
      rootElementName = elementName
      parser.abortParsing()
    }
  }

  // MARK: - Nesting Limit

  // XMLCoder decodes the recursive Outline model recursively, so deep nesting overflows the stack.
  private static let maximumNestingDepth = 16

  private final class NestingDepthLimiter: NSObject, XMLParserDelegate {
    private let maximumDepth: Int
    private var depth = 0
    private(set) var deepestDepth = 0

    init(maximumDepth: Int) {
      self.maximumDepth = maximumDepth
    }

    func parser(
      _ parser: XMLParser,
      didStartElement elementName: String,
      namespaceURI: String?,
      qualifiedName qName: String?,
      attributes attributeDict: [String: String] = [:]
    ) {
      depth += 1
      deepestDepth = max(deepestDepth, depth)
      if depth > maximumDepth { parser.abortParsing() }
    }

    func parser(
      _ parser: XMLParser,
      didEndElement elementName: String,
      namespaceURI: String?,
      qualifiedName qName: String?
    ) {
      depth -= 1
    }
  }

  // MARK: - Export Methods

  public struct ExportItem: Transferable {
    public init() {}

    public static var transferRepresentation: some TransferRepresentation {
      DataRepresentation(
        exportedContentType: PodcastOPML.contentType
      ) { item in
        try await exportSubscribedPodcasts()
      }
    }
  }

  package static func exportSubscribedPodcasts() async throws -> Data {
    let subscribedPodcasts = try await Container.shared.repo().allPodcasts(Podcast.subscribed)
    return try await generateOPML(from: subscribedPodcasts)
  }

  @concurrent private static func generateOPML(from podcasts: [Podcast]) async throws -> Data {
    let opml = PodcastOPML(
      head: Head(title: "PodHaven Subscriptions"),
      body: Body(
        outlines: podcasts.map { podcast in
          Body.Outline(text: podcast.title, xmlUrl: podcast.feedURL.absoluteString)
        }
      )
    )

    let encoder = XMLEncoder()
    encoder.outputFormatting = .prettyPrinted
    return try encoder.encode(
      opml,
      withRootKey: "opml",
      rootAttributes: ["version": "2.0"],
      header: XMLHeader(version: 1.0, encoding: "UTF-8")
    )
  }

  // MARK: - Models

  fileprivate struct Body: Codable, Sendable {
    fileprivate struct Outline: Codable, Sendable, DynamicNodeEncoding {
      let text: String?
      let title: String?
      let xmlUrl: String?
      let type: String?
      let outlines: [Outline]?

      init(text: String, xmlUrl: String, type: String = "rss") {
        self.text = text
        self.title = text
        self.xmlUrl = xmlUrl
        self.type = type
        self.outlines = nil
      }

      var name: String? {
        [text, title].compactMap { $0 }
          .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
      }

      var flattenedOutlines: [Outline] {
        guard let outlines
        else { return [self] }

        return [self] + outlines.flatMap { $0.flattenedOutlines }
      }

      static func nodeEncoding(for key: any CodingKey) -> XMLEncoder.NodeEncoding { .attribute }

      enum CodingKeys: String, CodingKey {
        case text, title, xmlUrl, type
        case outlines = "outline"
      }
    }
    fileprivate let outlines: [Outline]

    enum CodingKeys: String, CodingKey {
      case outlines = "outline"
    }
  }

  private struct Head: Codable, Sendable {
    let title: String?
  }

  private let head: Head?
  private let body: Body

  // MARK: - Data Accessors

  public struct RSSFeeds: Sendable {
    public let feeds: [(feedURL: FeedURL, title: String)]
    public let skippedCount: Int
  }

  public var rssFeeds: RSSFeeds {
    var feeds: [(feedURL: FeedURL, title: String)] = []
    var skippedCount = 0
    for outline in body.outlines.flatMap(\.flattenedOutlines) {
      guard let xmlUrl = outline.xmlUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
      else {
        if outline.type?.lowercased() == "rss" { skippedCount += 1 }
        continue
      }

      guard !xmlUrl.isEmpty
      else {
        skippedCount += 1
        continue
      }

      guard let url = URL(string: xmlUrl)
      else {
        Self.log.info("Unparseable feed URL '\(xmlUrl)' for outline '\(outline.name ?? "")'")
        skippedCount += 1
        continue
      }

      let feedURL: FeedURL
      do {
        feedURL = try FeedURL(url).convertToHTTPSURL()
      } catch {
        Self.log.caughtError(
          "Invalid feed URL '\(xmlUrl)' for outline '\(outline.name ?? "")'",
          error,
          level: .info
        )
        skippedCount += 1
        continue
      }
      feeds.append(
        (feedURL: feedURL, title: outline.name ?? feedURL.rawValue.host() ?? feedURL.absoluteString)
      )
    }
    return RSSFeeds(feeds: feeds, skippedCount: skippedCount)
  }

  public var title: String? { head?.title }
}
