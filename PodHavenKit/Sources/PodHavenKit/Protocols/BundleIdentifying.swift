// Copyright Justin Bishop, 2027

public import Foundation

public protocol BundleIdentifying: Sendable {
  var bundleIdentifier: String? { get }
  var infoDictionary: [String: Any]? { get }
}

extension Bundle: BundleIdentifying {}
