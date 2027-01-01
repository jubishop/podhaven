// Copyright Justin Bishop, 2026

import Foundation
public import GRDB
public import PodHavenKit

public enum QuietAudioProtection: String, Codable, DatabaseValueConvertible, DefaultsStorable,
  CaseIterable, Identifiable, Sendable
{
  case high, medium, low

  public var id: String { rawValue }
  public var title: String { rawValue.capitalized }

  public var threshold: Float {
    switch self {
    case .high: 0.001
    case .medium: Float(pow(10, -55.0 / 20))
    case .low: Float(pow(10, -50.0 / 20))
    }
  }

  public static func resolve(temporary: Self?, podcast: Self?, global: Self) -> Self {
    temporary ?? podcast ?? global
  }
}

public struct QuietAudioProtectionOverride: Equatable, Sendable {
  public let episodeID: Episode.ID
  public let protection: QuietAudioProtection

  public init(episodeID: Episode.ID, protection: QuietAudioProtection) {
    self.episodeID = episodeID
    self.protection = protection
  }
}
