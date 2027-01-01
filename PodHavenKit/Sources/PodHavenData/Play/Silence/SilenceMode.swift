// Copyright Justin Bishop, 2026

import Foundation
public import GRDB
public import PodHavenKit

public enum SilenceMode: String, Codable, DatabaseValueConvertible, DefaultsStorable, CaseIterable,
  Identifiable, Sendable
{
  case gentle, balanced, aggressive, off

  public var id: String { rawValue }
  public var title: String { rawValue.capitalized }

  public static func resolve(temporary: Self?, podcast: Self?, global: Self) -> Self {
    temporary ?? podcast ?? global
  }
}

public struct SilenceOverride: Equatable, Sendable {
  public let episodeID: Episode.ID
  public let mode: SilenceMode

  public init(episodeID: Episode.ID, mode: SilenceMode) {
    self.episodeID = episodeID
    self.mode = mode
  }
}

public struct SilenceSourceRejection: Equatable, Sendable {
  public let episodeID: Episode.ID
  public let filename: String
  public let generation: String

  public init(episodeID: Episode.ID, filename: String, generation: String) {
    self.episodeID = episodeID
    self.filename = filename
    self.generation = generation
  }
}

public struct QuietInterval: Codable, Equatable, Sendable {
  public let start: Double
  public let end: Double

  public init(start: Double, end: Double) {
    self.start = start
    self.end = end
  }
}

public struct SilencePolicy: Sendable {
  public let mode: SilenceMode
  public let rate: Double

  public init(mode: SilenceMode, rate: Double) {
    self.mode = mode
    self.rate = rate
  }

  public var minimumGap: Double {
    let baseline: Double =
      switch mode {
      case .gentle: 1.2
      case .balanced: 0.9
      case .aggressive: 0.65
      case .off: .infinity
      }
    return baseline / sqrt(safeRate)
  }

  public var padding: Double {
    let retained: Double =
      switch mode {
      case .gentle: 0.6
      case .balanced: 0.4
      case .aggressive: 0.28
      case .off: .infinity
      }
    return max(0.1, retained / sqrt(safeRate) / 2)
  }

  private var safeRate: Double {
    rate.isFinite && rate > 0 ? rate.clamped(to: 0.8...2.0) : 1
  }

  public func cut(in interval: QuietInterval, from time: Double) -> Double? {
    guard mode != .off, time.isFinite,
      interval.start.isFinite, interval.end.isFinite,
      interval.start >= 0, interval.end - interval.start >= minimumGap,
      time >= interval.start + padding,
      (interval.end - padding - time) / safeRate >= 0.15
    else { return nil }
    return interval.end - padding
  }
}
