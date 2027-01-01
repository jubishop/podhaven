// Copyright Justin Bishop, 2025

import Foundation
import PodHavenData

@MainActor protocol SortablePodcastList: AnyObject {
  associatedtype PodcastType: PodcastListable
  associatedtype SortMethodType: SortingMethod

  var currentSortMethod: SortMethodType { get set }
  var allSortMethods: [SortMethodType] { get }
}
