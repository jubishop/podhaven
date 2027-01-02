// Copyright Justin Bishop, 2025

public import Foundation

public protocol PodcastDisplayable: PodcastListable {
  var description: String { get }
  var link: URL? { get }
}
