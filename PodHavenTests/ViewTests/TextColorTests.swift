// Copyright Justin Bishop, 2026

import SwiftUI
import Testing
import UIKit

@testable import PodHaven

// Every text color keeps a 4.5:1 contrast on what the app puts text on, in light and dark mode. The
// UI tests audit light mode alone.
@Suite("Text colors")
@MainActor struct TextColorTests {
  nonisolated private static let texts: [(name: String, color: Color)] = [
    ("muted", .muted), ("danger", .danger), ("accent", .accentText),
  ]
  nonisolated private static let backgrounds: [(name: String, color: Color)] = [
    ("the screen", Color(uiColor: .systemBackground)),
    ("a grouped screen", Color(uiColor: .systemGroupedBackground)),
    ("a row", Color(uiColor: .secondarySystemGroupedBackground)),
  ]

  @Test(
    "text keeps its contrast",
    arguments: [UIUserInterfaceStyle.light, .dark],
    [UIUserInterfaceLevel.base, .elevated]
  )
  func textKeepsItsContrast(style: UIUserInterfaceStyle, level: UIUserInterfaceLevel) throws {
    let traits = traits(style, level)
    for background in Self.backgrounds {
      let behind = try RGB([background.color], traits)
      for text in Self.texts {
        let ratio = try RGB([text.color], traits, over: behind).contrast(with: behind)
        #expect(ratio >= 4.5, "\(text.name) on \(background.name) is \(ratio)")
      }
    }
  }

  @Test("an episode's date keeps its contrast on a new episode's tinted row")
  func mutedKeepsItsContrastOnANewEpisode() throws {
    for style in [UIUserInterfaceStyle.light, .dark] {
      let traits = traits(style, .base)
      let row = try RGB(
        [Color(uiColor: .secondarySystemGroupedBackground), .accentColor.opacity(0.25)],
        traits
      )
      #expect(try RGB([.muted], traits, over: row).contrast(with: row) >= 4.5)
    }
  }

  @Test("an unread badge's count keeps its contrast")
  func unreadBadgeKeepsItsContrast() throws {
    for style in [UIUserInterfaceStyle.light, .dark] {
      let traits = traits(style, .base)
      let badge = try RGB([.unreadBadge], traits)
      #expect(try RGB([.white], traits).contrast(with: badge) >= 4.5)
    }
  }

  @Test("the system's secondary label and blue fall short, so the measure can fail")
  func systemColorsFallShort() throws {
    let traits = traits(.light, .base)
    let white = try RGB([.white], traits)
    #expect(abs(try RGB([.black], traits).contrast(with: white) - 21) < 0.01)
    for color in [Color.secondary, .blue] {
      #expect(try RGB([color], traits, over: white).contrast(with: white) < 4.5)
    }
  }

  private func traits(
    _ style: UIUserInterfaceStyle,
    _ level: UIUserInterfaceLevel
  ) -> UITraitCollection {
    UITraitCollection {
      $0.userInterfaceStyle = style
      $0.userInterfaceLevel = level
    }
  }
}

// What a screen shows of colors laid over each other.
@MainActor private struct RGB {
  private let channels: [CGFloat]

  init(_ colors: [Color], _ traits: UITraitCollection, over back: RGB? = nil) throws {
    channels = try colors.reduce(back?.channels ?? [0, 0, 0]) { behind, color in
      let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
      let resolved = UIColor(color).resolvedColor(with: traits).cgColor
      let converted = resolved.converted(to: sRGB, intent: .defaultIntent, options: nil)
      let components = try #require(converted?.components)
      return zip(components, behind).map { $0 * components[3] + $1 * (1 - components[3]) }
    }
  }

  // WCAG's contrast ratio.
  func contrast(with other: RGB) -> CGFloat {
    let (one, two) = (luminance, other.luminance)
    return (max(one, two) + 0.05) / (min(one, two) + 0.05)
  }

  private var luminance: CGFloat {
    let linear = channels.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
  }
}
