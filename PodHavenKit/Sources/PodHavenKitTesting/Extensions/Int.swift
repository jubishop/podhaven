// Copyright Justin Bishop, 2027

public import Foundation
import PodHavenKit

extension Int {
  public var days: Duration {
    .hours(Double(self * 24))
  }

  public var daysAgo: Date {
    Date().addingTimeInterval(-days.asTimeInterval)
  }

  public var hoursAgo: Date {
    Date().addingTimeInterval(-TimeInterval(self * 3600))
  }

  public var minutesAgo: Date {
    Date().addingTimeInterval(-TimeInterval(self * 60))
  }
}
