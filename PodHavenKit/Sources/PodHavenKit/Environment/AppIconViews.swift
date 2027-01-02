// Copyright Justin Bishop, 2025

public import SwiftUI

public struct AppIconImage: View {
  @Environment(\.appIconBackdrop) private var backdrop
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.isEnabled) private var isEnabled

  let icon: AppIcon

  public var body: some View {
    icon.rawImage
      .foregroundStyle(
        backdrop?.color(of: icon, for: colorScheme) ?? icon.color(for: colorScheme)
      )
      .opacity(isEnabled ? 1 : 0.4)
  }
}

struct AppIconLabel: View {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.isEnabled) private var isEnabled

  let icon: AppIcon
  let text: String

  var body: some View {
    Label {
      Text(verbatim: text)
    } icon: {
      icon.rawImage
        .foregroundStyle(icon.color(for: colorScheme))
    }
    .opacity(isEnabled ? 1 : 0.4)
  }
}

struct AppIconLabelButton: View {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.isEnabled) private var isEnabled

  let icon: AppIcon
  let text: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      AppIconLabel(icon: icon, text: text)
    }
    .tint(icon.color(for: colorScheme))
    .opacity(isEnabled ? 1 : 0.4)
  }
}

// The 44 points a side around a small button, where iOS takes its taps. An audit sees only the button's
// own frame until this is its content shape for `.accessibility`, which moves nothing.
public struct HitRegion: Shape {
  private static let minimumSide: CGFloat = 44

  public init() {}

  public func path(in rect: CGRect) -> Path {
    Path(
      rect.insetBy(
        dx: min(0, (rect.width - Self.minimumSide) / 2),
        dy: min(0, (rect.height - Self.minimumSide) / 2)
      )
    )
  }
}

// These buttons show no text, so UI tests find them by the identifier that names the icon.

struct AppIconImageButton: View {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.isEnabled) private var isEnabled

  let icon: AppIcon
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      AppIconImage(icon: icon)
    }
    .contentShape(.accessibility, HitRegion())
    .tint(icon.color(for: colorScheme))
    .accessibilityIdentifier(icon.text)
    .opacity(isEnabled ? 1 : 0.4)
  }
}

// A swipe action's button takes its tint as its background, so its icon keeps the color the
// system gives it.
struct AppIconSwipeButton: View {
  @Environment(\.colorScheme) private var colorScheme

  let icon: AppIcon
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      icon.rawImage
    }
    .tint(icon.color(for: colorScheme))
    .accessibilityIdentifier(icon.text)
  }
}
