// Copyright Justin Bishop, 2025

public import Foundation

extension Duration {
  // MARK: - Conversions

  public var asTimeInterval: TimeInterval { TimeInterval.seconds(self / .seconds(1)) }

  // MARK: - Creation Helpers

  public static func milliseconds(_ milliseconds: Double) -> Duration {
    seconds(milliseconds / 1000)
  }

  public static func minutes(_ minutes: Double) -> Duration {
    seconds(minutes * 60)
  }

  public static func hours(_ hours: Double) -> Duration {
    seconds(hours * 3600)
  }

  public static func days(_ days: Double) -> Duration {
    seconds(days * 86_400)
  }
}
