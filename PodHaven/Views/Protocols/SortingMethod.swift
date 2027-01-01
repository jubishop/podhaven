// Copyright Justin Bishop, 2025

import Foundation
import PodHavenKit

protocol SortingMethod: CaseIterable, Hashable {
  var appIcon: AppIcon { get }
}
