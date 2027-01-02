// Copyright Justin Bishop, 2025

import Foundation

@MainActor public protocol SortablePodcastList: AnyObject {
  associatedtype PodcastType: PodcastListable
  associatedtype SortMethodType: SortingMethod

  var currentSortMethod: SortMethodType { get set }
  var allSortMethods: [SortMethodType] { get }
}
