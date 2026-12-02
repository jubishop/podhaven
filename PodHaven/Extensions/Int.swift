// Copyright Justin Bishop, 2025

import Foundation

extension Int {
  var days: Duration {
    .hours(Double(self * 24))
  }

  var daysAgo: Date {
    Date().addingTimeInterval(-days.asTimeInterval)
  }

  func zeroPadded(to length: Int) -> String {
    let str = String(self)
    let paddingNeeded = length - str.count
    guard paddingNeeded > 0 else { return str }
    return String(repeating: "0", count: paddingNeeded) + str
  }
}
