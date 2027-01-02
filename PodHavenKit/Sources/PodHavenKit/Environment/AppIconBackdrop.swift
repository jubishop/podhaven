// Copyright Justin Bishop, 2027

public import SwiftUI

// What an icon or a mark is on, where its own color can't always be made out.
public enum AppIconBackdrop: Sendable {
  // The expanded player's, which shows any artwork through it.
  case playerGlass
  // The same on the player's progress bar, where a layer behind it makes it paler in light mode and
  // darker in dark mode.
  case progressBarGlass

  // The glass's luminance over the artwork that leaves it nearest to the icons: black in light mode, and
  // pure green in dark mode.
  private var darkestLightGlass: Float {
    switch self {
    case .playerGlass: 0.23
    case .progressBarGlass: 0.3
    }
  }
  private var palestDarkGlass: Float {
    switch self {
    case .playerGlass: 0.165
    case .progressBarGlass: 0.13
    }
  }
  // An icon needs 3:1. The rest allows for the screen's rounding.
  private static let contrast: Float = 3.1

  // Dark mode's icons are white, except one that is on. Each other icon has a shade of its own color.
  @MainActor public func color(of icon: AppIcon, for colorScheme: ColorScheme) -> Color {
    if colorScheme == .dark, !showsThatItIsOn(icon) { return .white }
    return shade(of: icon.color(for: colorScheme), for: colorScheme)
  }

  // The color with only as much black or white in it as its contrast needs.
  public func shade(of color: Color, for colorScheme: ColorScheme) -> Color {
    var environment = EnvironmentValues()
    environment.colorScheme = colorScheme
    let resolved = color.resolve(in: environment)
    if colorScheme == .dark {
      let palest = Self.contrast * (palestDarkGlass + 0.05) - 0.05
      return resolved.luminance < palest ? resolved.mixed(with: 1, toLuminance: palest) : color
    }
    let darkest = (darkestLightGlass + 0.05) / Self.contrast - 0.05
    return resolved.luminance > darkest ? resolved.mixed(with: 0, toLuminance: darkest) : color
  }

  // A rating and stop-after-episode also show by their color that they are on.
  @MainActor private func showsThatItIsOn(_ icon: AppIcon) -> Bool {
    switch icon {
    case .loveEpisode, .likeEpisode, .dislikeEpisode, .notInterestedEpisode, .stopAfterEpisodeOn:
      true
    default: false
    }
  }
}

extension EnvironmentValues {
  // Applies to the icons of images and image buttons, not to those of labels, which a menu shows.
  @Entry public var appIconBackdrop: AppIconBackdrop?
}

extension Color.Resolved {
  fileprivate var luminance: Float {
    0.2126 * linearRed + 0.7152 * linearGreen + 0.0722 * linearBlue
  }

  // Mixes in black, as 0, or white, as 1, which keeps the hue.
  fileprivate func mixed(with gray: Float, toLuminance target: Float) -> Color {
    let amount = (target - luminance) / (gray - luminance)
    func mix(_ channel: Float) -> Float { channel + amount * (gray - channel) }
    return Color(
      Color.Resolved(
        colorSpace: .sRGBLinear,
        red: mix(linearRed),
        green: mix(linearGreen),
        blue: mix(linearBlue)
      )
    )
  }
}
