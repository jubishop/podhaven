// Copyright Justin Bishop, 2025

public import Foundation

extension TimeInterval {
  // MARK: - Creation Helpers

  public static func milliseconds(_ milliseconds: Double) -> TimeInterval {
    TimeInterval(milliseconds / 1000)
  }

  public static func seconds(_ seconds: Double) -> TimeInterval {
    TimeInterval(seconds)
  }

  public static func minutes(_ minutes: Double) -> TimeInterval {
    TimeInterval(minutes * 60)
  }

  public static func hours(_ hours: Double) -> TimeInterval {
    TimeInterval(hours * 3600)
  }

  public static func days(_ days: Double) -> TimeInterval {
    TimeInterval(days * 86400)
  }

  // MARK: - Formatting

  public var compactReadableFormat: String {
    guard let (hours, minutes, seconds) = formattedParts
    else { return "Unknown" }

    return negate(
      hours != 0
        ? "\(hours)h \(minutes)m"
        : minutes != 0
          ? "\(minutes)m \(seconds)s"
          : "\(seconds)s"
    )
  }

  public var playbackTimeFormat: String {
    guard let (hours, minutes, seconds) = formattedParts
    else { return "Unknown" }

    return negate(
      hours != 0
        ? "\(hours):\(minutes.zeroPadded(to: 2)):\(seconds.zeroPadded(to: 2))"
        : "\(minutes):\(seconds.zeroPadded(to: 2))"
    )
  }

  private func negate(_ formattedString: String) -> String {
    self < 0 ? "-\(formattedString)" : formattedString
  }

  private var formattedParts: (Int, Int, Int)? {
    guard let totalSeconds = Int(exactly: rounded(.towardZero))
    else { return nil }

    let hours = abs(totalSeconds / 3600)
    let minutes = abs((totalSeconds % 3600) / 60)
    let seconds = abs(totalSeconds % 60)

    return (hours, minutes, seconds)
  }
}
