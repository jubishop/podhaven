// Copyright Justin Bishop, 2025

public import CoreMedia
public import GRDB
import PodHavenKit

extension CMTime:
  @retroactive Codable,
  @retroactive CustomStringConvertible,
  @retroactive DatabaseValueConvertible
{
  // MARK: - Conversions

  public var asTimeInterval: TimeInterval { TimeInterval.seconds(CMTimeGetSeconds(self)) }

  public var safe: CMTime {
    guard isValid, isNumeric else { return .zero }
    return self
  }

  // Nil for an asset's duration when it is zero, indefinite, or otherwise tells nothing.
  public var ifKnown: CMTime? {
    guard isNumeric, seconds.isFinite, seconds > 0 else { return nil }
    return self
  }

  // Floor of the second-count, returning 0 for any non-positive, indefinite,
  // or non-finite time and saturating at Int.max. Use when feeding
  // integer-second math (e.g. bitmap chunk indices) where negatives, NaN, or
  // +∞ would silently corrupt results.
  public var positiveFiniteSeconds: Int {
    guard isValid, !isIndefinite else { return 0 }
    let s = seconds
    guard s.isFinite, s > 0 else { return 0 }
    return Int(exactly: s.rounded(.down)) ?? Int.max
  }

  // MARK: - Creation Helpers

  public static func milliseconds(_ milliseconds: Double) -> CMTime {
    seconds(milliseconds / 1000)
  }

  public static func seconds(_ seconds: Double) -> CMTime {
    CMTime(seconds: seconds, preferredTimescale: 60)
  }

  public static func minutes(_ minutes: Double) -> CMTime {
    seconds(minutes * 60)
  }

  // MARK: - CustomStringConvertible

  private var timeComponents: (hours: Int, minutes: Int, seconds: Int)? {
    guard let totalSeconds = Int(exactly: CMTimeGetSeconds(self).rounded(.towardZero))
    else { return nil }

    let hours = totalSeconds / 3600
    let minutes = (totalSeconds % 3600) / 60
    let seconds = totalSeconds % 60

    return (hours, minutes, seconds)
  }

  public var description: String {
    guard let (hours, minutes, seconds) = timeComponents
    else { return "Unknown" }

    guard hours > 0
    else { return "\(minutes):\(seconds.zeroPadded(to: 2))" }

    return "\(hours):\(minutes.zeroPadded(to: 2)):\(seconds.zeroPadded(to: 2))"
  }

  public var shortDescription: String {
    guard let (hours, minutes, seconds) = timeComponents
    else { return "Unknown" }

    guard hours > 0
    else { return "\(minutes)m \(seconds)s" }

    return "\(hours)h \(minutes)m"
  }

  // MARK: - Codable

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(seconds)
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    self = CMTime.seconds(try container.decode(Double.self))
  }

  // MARK: - DatabaseValueConvertible

  public var databaseValue: DatabaseValue {
    if !isValid { return .null }

    return seconds.databaseValue
  }

  public static func fromDatabaseValue(_ dbValue: DatabaseValue) -> CMTime? {
    guard let seconds = Double.fromDatabaseValue(dbValue)
    else { return nil }

    return CMTime.seconds(seconds)
  }
}
