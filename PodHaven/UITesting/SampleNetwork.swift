// Copyright Justin Bishop, 2026

#if DEBUG
import CoreMedia
import Foundation
import Logging
import PodHavenKit
import UIKit

// Answers the app's requests with the sample podcasts, and fails any other request, so a UI test
// never depends on a server.
final class SampleNetwork: URLProtocol {
  private static let log = Log.as(LogSubsystem.App.uiTesting)

  static var configuration: URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SampleNetwork.self]
    return configuration
  }

  // MARK: - URLProtocol

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url,
      let (data, mimeType) = Self.answer(to: url),
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": mimeType, "Content-Length": String(data.count)]
      )
    else {
      Self.log.error("No sample answers \(String(describing: request.url))")
      client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
      return
    }

    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: data)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}

  // MARK: - Answers

  private static func answer(to url: URL) -> (data: Data, mimeType: String)? {
    switch url.host() {
    case SamplePodcast.host: file(at: url)
    case "itunes.apple.com": directoryResults(for: url).map { ($0, "application/json") }
    default: nil
    }
  }

  private static func file(at url: URL) -> (data: Data, mimeType: String)? {
    for podcast in SamplePodcast.all {
      if url == podcast.feedURL { return (feed(for: podcast), "application/rss+xml") }
      if url == podcast.imageURL { return (image(podcast.artwork), "image/png") }
      for episode in podcast.episodes {
        if url == podcast.mediaURL(for: episode) { return (SampleAudio.data, "audio/wav") }
        if let artwork = episode.artwork, url == podcast.imageURL(for: episode) {
          return (image(artwork), "image/png")
        }
      }
    }
    return nil
  }

  private static func image(_ color: UIColor) -> Data {
    let size = CGSize(width: 300, height: 300)
    return UIGraphicsImageRenderer(size: size)
      .pngData { context in
        color.setFill()
        context.fill(CGRect(origin: .zero, size: size))
      }
  }

  private static func feed(for podcast: SamplePodcast) -> Data {
    let now = Date()
    let items = podcast.episodes.map { episode in
      let mediaURL = podcast.mediaURL(for: episode).absoluteString
      var image = ""
      if let url = podcast.imageURL(for: episode) {
        image = #"<itunes:image href="\#(url.absoluteString)"/>"#
      }
      return """
        <item>
          <title>\(episode.title)</title>
          <guid isPermaLink="false">\(mediaURL)</guid>
          <enclosure url="\(mediaURL)" length="\(SampleAudio.data.count)" type="audio/wav"/>
          <pubDate>\(Date.rfc2822.string(from: episode.pubDate(asOf: now)))</pubDate>
          <description>\(podcast.description(of: episode))</description>
          <itunes:duration>\(Int(SampleAudio.duration.seconds))</itunes:duration>
          \(image)
        </item>
        """
    }
    return Data(
      """
      <?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
      <channel>
        <title>\(podcast.title)</title>
        <description>\(podcast.description)</description>
        <itunes:image href="\(podcast.imageURL.absoluteString)"/>
        \(items.joined(separator: "\n"))
      </channel>
      </rss>
      """
      .utf8
    )
  }

  // MARK: - Podcast Directory

  private struct Directory: Encodable {
    struct Podcast: Encodable {
      let kind = "podcast"
      let collectionId: Int
      let collectionName: String
      let feedUrl: URL
      let artworkUrl600: URL
      let description: String
      let trackCount: Int
      let releaseDate: Date?
    }

    let results: [Podcast]
  }

  private struct Chart: Encodable {
    struct Feed: Encodable {
      let entry: [Entry]
    }

    struct Entry: Encodable {
      let id: [String: [String: String]]
    }

    let feed: Feed
  }

  private static func directoryResults(for url: URL) -> Data? {
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func value(_ name: String) -> String { query.first { $0.name == name }?.value ?? "" }

    switch url.path() {
    case "/search":
      let term = value("term")
      return directory(
        of: SamplePodcast.all.filter { $0.title.localizedCaseInsensitiveContains(term) }
      )
    case "/lookup":
      let ids = value("id").split(separator: ",")
      return directory(of: SamplePodcast.all.filter { ids.contains("\($0.iTunesID)") })
    case let path where path.contains("/rss/toppodcasts/"):
      let entries = SamplePodcast.library.map { podcast in
        Chart.Entry(id: ["attributes": ["im:id": String(podcast.iTunesID)]])
      }
      return json(Chart(feed: Chart.Feed(entry: entries)))
    default:
      return nil
    }
  }

  private static func directory(of podcasts: [SamplePodcast]) -> Data {
    let now = Date()
    return json(
      Directory(
        results: podcasts.map { podcast in
          Directory.Podcast(
            collectionId: podcast.iTunesID,
            collectionName: podcast.title,
            feedUrl: podcast.feedURL,
            artworkUrl600: podcast.imageURL,
            description: podcast.description,
            trackCount: podcast.episodes.count,
            releaseDate: podcast.episodes.map { $0.pubDate(asOf: now) }.max()
          )
        }
      )
    )
  }

  private static func json(_ value: some Encodable) -> Data {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    do {
      return try encoder.encode(value)
    } catch {
      Assert.fatal("Couldn't encode a sample answer: \(ErrorKit.message(for: error))")
    }
  }
}
#endif
