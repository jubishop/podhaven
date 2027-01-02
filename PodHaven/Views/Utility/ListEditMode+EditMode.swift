// Copyright Justin Bishop, 2027

import PodHavenData
import SwiftUI

extension ListEditMode {
  // For a view to bind as its environment's edit mode.
  var environmentValue: EditMode {
    get {
      switch self {
      case .inactive: .inactive
      case .transient: .transient
      case .active: .active
      }
    }
    set {
      self =
        switch newValue {
        case .inactive: .inactive
        case .transient: .transient
        case .active: .active
        @unknown default: .active
        }
    }
  }
}
