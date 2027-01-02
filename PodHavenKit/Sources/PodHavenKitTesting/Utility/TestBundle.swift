// Copyright Justin Bishop, 2025

public import Foundation
import PodHavenKit

// The folders in Fixtures.
public enum AssetFolder: String {
  case opml = "OPML"
  case iTunesResults
  case feedRSS = "FeedRSS"
  case webVTT = "WebVTT"

  fileprivate var fileExtension: String {
    switch self {
    case .opml: "opml"
    case .iTunesResults: "json"
    case .feedRSS: "rss"
    case .webVTT: "vtt"
    }
  }
}

public enum TestBundle {
  public static func loadAsset(named name: String, in folder: AssetFolder) -> Data {
    guard
      let url = Bundle.module.url(
        forResource: name,
        withExtension: folder.fileExtension,
        subdirectory: "Fixtures/\(folder.rawValue)"
      )
    else { Assert.fatal("No \(folder.rawValue) fixture named \(name)") }
    do {
      return try Data(contentsOf: url)
    } catch {
      Assert.fatal("Could not read \(url.lastPathComponent): \(error)")
    }
  }
}
