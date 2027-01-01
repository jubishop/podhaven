// Copyright Justin Bishop, 2025

public import Foundation

extension Date {
  public func approximatelyEquals(_ date: Date, accuracy: Duration = .seconds(10)) -> Bool {
    abs(self.timeIntervalSince1970 - date.timeIntervalSince1970)
      < Double(accuracy.components.seconds) + (Double(accuracy.components.attoseconds) / 1e18)
  }
}
