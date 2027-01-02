// Copyright Justin Bishop, 2027

import Foundation
public import PodHavenKit

// Stands in for the app's bundle where a test process has none of its own.
public struct FakeBundle: BundleIdentifying {
  public let bundleIdentifier: String? = "com.artisanalsoftware.PodHaven"
  public var infoDictionary: [String: Any]? {
    ["AppGroupID": "group.podhaven.tests", "CFBundleExecutable": "PodHaven"]
  }

  public init() {}
}
