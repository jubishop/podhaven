// Copyright Justin Bishop, 2025

import Foundation

extension Int {
  var minutesAgo: Date {
    Date().addingTimeInterval(-TimeInterval(self * 60))
  }

  var hoursAgo: Date {
    Date().addingTimeInterval(-TimeInterval(self * 3600))
  }
}
