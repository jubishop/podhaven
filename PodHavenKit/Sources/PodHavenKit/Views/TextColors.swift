// Copyright Justin Bishop, 2026

#if canImport(UIKit)
public import SwiftUI
import UIKit

// Text colors that keep a 4.5:1 contrast at small sizes in light and dark mode, which the system's
// secondary label, red, and blue fall short of. The first two match the owner's other apps.
extension ShapeStyle where Self == Color {
  // De-emphasized text, such as a section's title and an episode's date.
  public static var muted: Color { Color(uiColor: .label).opacity(0.7) }

  // Errors and destructive actions.
  public static var danger: Color { TextColor.danger }

  // Text that acts like a link or a button. Icons keep the accent color itself.
  public static var accentText: Color { TextColor.accent }

  // What an unread badge's white count is on.
  public static var unreadBadge: Color { Color(red: 0.88, green: 0.14, blue: 0.17) }

  // What a prominent button's white title is on.
  public static var prominentButton: Color { Color(red: 0, green: 0.4, blue: 0.8) }
}

// Made once, since two dynamic colors with the same values aren't equal, and neither are texts in them.
private enum TextColor {
  static let danger = Color(
    light: UIColor(red: 0.72, green: 0.09, blue: 0.09, alpha: 1),
    dark: UIColor(red: 1, green: 0.63, blue: 0.6, alpha: 1)
  )
  static let accent = Color(
    light: UIColor(red: 0, green: 0.4, blue: 0.8, alpha: 1),
    dark: UIColor(red: 0.25, green: 0.62, blue: 1, alpha: 1)
  )
}

extension Color {
  fileprivate init(light: UIColor, dark: UIColor) {
    self.init(
      uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? dark : light
      }
    )
  }
}
#else
public import SwiftUI

extension ShapeStyle where Self == Color {
  // Lets a description's text build on a Mac, which only the tests do.
  public static var accentText: Color { Color(red: 0, green: 0.4, blue: 0.8) }
}
#endif
