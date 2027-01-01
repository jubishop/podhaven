// Copyright Justin Bishop, 2025

import Foundation
import PodHavenKit
import UIKit

@testable import PodHaven

enum AssetFolder: String {
  case opml = "OPML"
  case iTunesResults
  case feedRSS = "FeedRSS"
}

enum TestBundle {
  private final class Token {}

  static func loadAsset(named name: String, in folder: AssetFolder) -> Data {
    let namespacedName = "\(folder.rawValue)/\(name)"
    guard let dataAsset = NSDataAsset(name: namespacedName, bundle: Bundle(for: Token.self))
    else { Assert.fatal("Could not load data asset: \(namespacedName) from test bundle") }

    return dataAsset.data
  }
}
