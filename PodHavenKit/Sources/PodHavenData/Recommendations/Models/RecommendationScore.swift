// Copyright Justin Bishop, 2026

public struct RecommendationScore: Sendable {
  public let value: Float
  public let reasons: RecommendationReason

  // Stretches the [0.5, max] segment onto [0.5, 1.0] so the top observed
  // candidate displays as 100%, leaving sub-baseline scores untouched.
  static func rescaledForDisplay(value: Float, max: Float) -> Float {
    guard value > 0.5, max > 0.5 else { return value }
    let stretched = (value - 0.5) * 0.5 / (max - 0.5)
    return Swift.min(1.0, 0.5 + stretched)
  }

  func rescaledForDisplay(max: Float) -> RecommendationScore {
    RecommendationScore(
      value: Self.rescaledForDisplay(value: value, max: max),
      reasons: reasons
    )
  }
}

public struct RecommendationReason: OptionSet, Hashable, Sendable {
  public let rawValue: UInt8

  public init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  public static let similarToLiked = Self(rawValue: 1 << 0)
  public static let podcastAffinity = Self(rawValue: 1 << 1)
  public static let recentlyPublished = Self(rawValue: 1 << 2)

  public var orderedMembers: [Self] {
    Self.displayOrder.filter { contains($0) }
  }

  private static let displayOrder: [Self] = [
    .similarToLiked,
    .podcastAffinity,
    .recentlyPublished,
  ]
}
