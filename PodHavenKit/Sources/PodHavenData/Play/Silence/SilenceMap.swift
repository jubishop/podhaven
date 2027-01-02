// Copyright Justin Bishop, 2026

public enum SilenceAnalysisError: Error {
  case invalidAudio
  case tooManyIntervals
}

public struct SilenceMap: Codable, Equatable, Sendable {
  public static let detectorVersion = 2
  public static let maximumIntervals = 100_000
  public let duration: Double
  public let high: [QuietInterval]
  public let medium: [QuietInterval]
  public let low: [QuietInterval]

  public init(
    duration: Double,
    high: [QuietInterval],
    medium: [QuietInterval],
    low: [QuietInterval]
  ) {
    self.duration = duration
    self.high = high
    self.medium = medium
    self.low = low
  }

  public func intervals(for protection: QuietAudioProtection) -> [QuietInterval] {
    switch protection {
    case .high: high
    case .medium: medium
    case .low: low
    }
  }

  public var intervalCount: Int { high.count + medium.count + low.count }

  public var isValid: Bool {
    guard duration.isFinite, duration > 0, intervalCount <= Self.maximumIntervals else {
      return false
    }
    for protection in QuietAudioProtection.allCases {
      var previousEnd = 0.0
      for interval in intervals(for: protection) {
        guard interval.start.isFinite, interval.end.isFinite,
          interval.start >= previousEnd, interval.end > interval.start, interval.end <= duration
        else { return false }
        previousEnd = interval.end
      }
    }
    return true
  }
}
