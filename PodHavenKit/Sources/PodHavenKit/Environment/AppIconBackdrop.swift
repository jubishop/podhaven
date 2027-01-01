// Copyright Justin Bishop, 2027

public import SwiftUI

// What an icon is on, where its own color can't always be made out.
public enum AppIconBackdrop: Sendable {
  // The expanded player's, which shows any artwork through it.
  case playerGlass
}

extension EnvironmentValues {
  // Applies to the icons of images and image buttons, not to those of labels, which a menu shows.
  @Entry public var appIconBackdrop: AppIconBackdrop?
}

extension AppIcon {
  public func color(for colorScheme: ColorScheme, on backdrop: AppIconBackdrop?) -> Color {
    switch backdrop {
    case .playerGlass: playerColor(for: colorScheme)
    case nil: color(for: colorScheme)
    }
  }

  // MARK: - Player Glass

  // The glass's luminance over the artwork that leaves it nearest to the icons: black in light mode, and
  // pure green in dark mode.
  private static let darkestLightGlass: Float = 0.23
  private static let palestDarkGlass: Float = 0.165
  // An icon needs 3:1. The rest allows for the screen's rounding.
  private static let contrast: Float = 3.1

  // A rating and stop-after-episode also show by their color that they are on.
  private var showsThatItIsOn: Bool {
    switch self {
    case .loveEpisode, .likeEpisode, .dislikeEpisode, .notInterestedEpisode, .stopAfterEpisodeOn:
      true
    default: false
    }
  }

  // Dark mode's icons are white, except one that is on. Each other icon has its own color, with only as
  // much black or white in it as its contrast needs.
  private func playerColor(for colorScheme: ColorScheme) -> Color {
    let isDark = colorScheme == .dark
    if isDark, !showsThatItIsOn { return .white }

    var environment = EnvironmentValues()
    environment.colorScheme = colorScheme
    let own = color(for: colorScheme)
    let resolved = own.resolve(in: environment)
    if isDark {
      let palest = Self.contrast * (Self.palestDarkGlass + 0.05) - 0.05
      return resolved.luminance < palest ? resolved.mixed(with: 1, toLuminance: palest) : own
    }
    let darkest = (Self.darkestLightGlass + 0.05) / Self.contrast - 0.05
    return resolved.luminance > darkest ? resolved.mixed(with: 0, toLuminance: darkest) : own
  }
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
