// Copyright Justin Bishop, 2025

import Foundation
import PodHavenData

@MainActor protocol SortableEpisodeList: AnyObject {
  associatedtype EpisodeType: EpisodeListable
  associatedtype SortMethodType: SortingMethod

  var currentSortMethod: SortMethodType { get set }
  var allSortMethods: [SortMethodType] { get }
}
