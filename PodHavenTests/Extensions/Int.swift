// Copyright Justin Bishop, 2025

import Foundation

extension Int {
  var minutesAgo: Date {
    Date().addingTimeInterval(-TimeInterval(self * 60))
  }

  var hoursAgo: Date {
    Date().addingTimeInterval(-TimeInterval(self * 3600))
  }

  func zeroPadded(to length: Int) -> String {
    let digits = String(self)
    return String(repeating: "0", count: Swift.max(0, length - digits.count)) + digits
  }
}
