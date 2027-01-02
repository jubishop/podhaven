// Copyright Justin Bishop, 2025

public import Foundation
import PodHavenKit

extension URL: Stringable {
  public var toString: String { self.absoluteString }

  public static let placeholder: URL = {
    guard let url = URL(string: "about:blank") else {
      Assert.fatal("Failed to create placeholder URL from 'about:blank'")
    }
    return url
  }()

  public func convertToHTTPSURL() throws(URLError) -> URL {
    guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false)
    else { throw URLError(.badURL, userInfo: ["message": "URL: \(self) cannot be components."]) }

    if components.scheme == nil {
      guard let modifiedComponents = URLComponents(string: "https://" + self.absoluteString)
      else { throw URLError(.badURL, userInfo: ["message": "URL: \(self) cannot prepend https."]) }
      components = modifiedComponents
    }

    components.scheme = components.scheme?.lowercased()
    if components.scheme == "http" { components.scheme = "https" }
    guard let url = components.url
    else { throw URLError(.badURL, userInfo: ["message": "No components.url: \(components)"]) }

    try url.validate()
    return url
  }

  public func convertToHTTPSURL(relativeTo base: URL) throws(URLError) -> URL {
    guard let url = URL(string: absoluteString, relativeTo: base)?.absoluteURL, url.scheme != nil
    else {
      throw URLError(.badURL, userInfo: ["message": "URL: \(self) cannot resolve against \(base)."])
    }

    return try url.convertToHTTPSURL()
  }

  public func validate() throws(URLError) {
    guard let scheme = self.scheme, scheme == "https"
    else { throw URLError(.badURL, userInfo: ["message": "URL: \(self) must use https scheme."]) }
    guard let host = self.host, !host.isEmpty
    else { throw URLError(.badURL, userInfo: ["message": "URL: \(self) must have a valid host."]) }
  }

  public func hash(to length: Int = 4) -> String { absoluteString.hash(to: length) }
}
