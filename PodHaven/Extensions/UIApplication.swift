// Copyright Justin Bishop, 2026

import UIKit

extension UIApplication.State {
  var name: String {
    switch self {
    case .active: "active"
    case .inactive: "inactive"
    case .background: "background"
    @unknown default: "unknown"
    }
  }
}
