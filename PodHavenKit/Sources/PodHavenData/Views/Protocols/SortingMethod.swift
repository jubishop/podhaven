// Copyright Justin Bishop, 2025

import Foundation
public import PodHavenKit

public protocol SortingMethod: CaseIterable, Hashable {
  var appIcon: AppIcon { get }
}
