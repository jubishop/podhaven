// Copyright Justin Bishop, 2025

public import Foundation
import Logging
import PodHavenKit
public import Tagged

public typealias ITunesPodcastID = Tagged<ITunesURL, Int>

public struct ITunesURL: Sendable {
  private static let log = Log.as(LogSubsystem.App.iTunesURL)
  private static let podcastEntity = "podcast"
  private static let podcastsHost = "podcasts.apple.com"
  private static var countryCode: String {
    Locale.current.region?.identifier.lowercased() ?? "us"
  }

  // MARK: - URL Analysis

  public static func isPodcastURL(_ url: URL) -> Bool {
    // https://podcasts.apple.com/us/podcast/podcast-name/id1234567890
    guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased()
    else { return false }

    return host == podcastsHost || host.hasSuffix(".\(podcastsHost)")
  }

  public static func extractPodcastID(from url: URL) -> ITunesPodcastID? {
    let pathComponents = url.path.components(separatedBy: "/")
    for component in pathComponents {
      if component.hasPrefix("id"), component.count > 2 {
        let idString = String(component.dropFirst(2))
        if let iTunesID = Int(idString) { return ITunesPodcastID(rawValue: iTunesID) }
      }
    }
    log.warning("Failed to extract podcast ID from: \(url)")
    return nil
  }

  // MARK: - Static Searches

  public static func searchRequest(for term: String, limit: Int) -> URLRequest {
    buildRequest(
      path: "/search",
      queryItems: [
        URLQueryItem(name: "term", value: term),
        URLQueryItem(name: "media", value: podcastEntity),
        URLQueryItem(name: "entity", value: podcastEntity),
        URLQueryItem(name: "limit", value: String(limit)),
        URLQueryItem(name: "country", value: countryCode),
      ]
    )
  }

  public static func topPodcastsRequest(genreID: Int? = nil, limit: Int) -> URLRequest {
    Assert.precondition(limit > 1, "Limit must be greater than 1")

    var pathComponents = [countryCode, "rss", "toppodcasts", "limit=\(limit)"]

    if let genreID {
      pathComponents.append("genre=\(genreID)")
    }

    pathComponents.append("json")

    return buildRequest(path: "/" + pathComponents.joined(separator: "/"))
  }

  // MARK: - Static Lookups

  public static func lookupRequest(podcastIDs: [ITunesPodcastID]) -> URLRequest {
    buildRequest(
      path: "/lookup",
      queryItems: [
        URLQueryItem(name: "id", value: podcastIDs.map(String.init).joined(separator: ",")),
        URLQueryItem(name: "media", value: podcastEntity),
        URLQueryItem(name: "entity", value: podcastEntity),
        URLQueryItem(name: "country", value: countryCode),
      ]
    )
  }

  // MARK: - Private Helpers

  private static func buildRequest(path: String, queryItems: [URLQueryItem] = []) -> URLRequest {
    var components = URLComponents()
    components.scheme = "https"
    components.host = "itunes.apple.com"
    components.path = path
    components.queryItems = queryItems

    guard let url = components.url
    else { Assert.fatal("Unable to build request from components: \(components)") }

    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.addValue("PodHaven", forHTTPHeaderField: "User-Agent")

    return request
  }
}
