// Copyright Justin Bishop, 2025

public import Foundation

extension Int {
  public var days: Duration {
    .hours(Double(self * 24))
  }

  public var daysAgo: Date {
    Date().addingTimeInterval(-days.asTimeInterval)
  }

  public func zeroPadded(to length: Int) -> String {
    let str = String(self)
    let paddingNeeded = length - str.count
    guard paddingNeeded > 0 else { return str }
    return String(repeating: "0", count: paddingNeeded) + str
  }
}
