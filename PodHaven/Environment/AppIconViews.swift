// Copyright Justin Bishop, 2025

import SwiftUI

struct AppIconImage: View {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.isEnabled) private var isEnabled

  let icon: AppIcon

  var body: some View {
    icon.rawImage
      .foregroundStyle(icon.color(for: colorScheme))
      .opacity(isEnabled ? 1 : 0.4)
  }
}

struct AppIconLabel: View {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.isEnabled) private var isEnabled

  let icon: AppIcon
  let textKey: LocalizedStringKey

  init(icon: AppIcon) {
    self.icon = icon
    self.textKey = icon.textKey
  }

  init(icon: AppIcon, textKey: LocalizedStringKey) {
    self.icon = icon
    self.textKey = textKey
  }

  var body: some View {
    Label {
      Text(textKey)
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
  let textKey: LocalizedStringKey
  let action: () -> Void

  init(icon: AppIcon, action: @escaping () -> Void) {
    self.icon = icon
    self.textKey = icon.textKey
    self.action = action
  }

  init(icon: AppIcon, textKey: LocalizedStringKey, action: @escaping () -> Void) {
    self.icon = icon
    self.textKey = textKey
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      AppIconLabel(icon: icon, textKey: textKey)
    }
    .tint(icon.color(for: colorScheme))
    .opacity(isEnabled ? 1 : 0.4)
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
