// Copyright Justin Bishop, 2026

import SwiftUI

struct AccessibilityStackedToggleStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    AccessibilityStackedToggle(configuration: configuration)
  }
}

extension ToggleStyle where Self == AccessibilityStackedToggleStyle {
  static var stackedAtAccessibilitySizes: AccessibilityStackedToggleStyle {
    AccessibilityStackedToggleStyle()
  }
}

private struct AccessibilityStackedToggle: View {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  let configuration: ToggleStyleConfiguration

  var body: some View {
    if dynamicTypeSize.isAccessibilitySize {
      Toggle(configuration)
        .toggleStyle(.stacked)
    } else {
      Toggle(configuration)
        .toggleStyle(.switch)
    }
  }
}

struct AccessibilityStackedLabeledContentStyle: LabeledContentStyle {
  func makeBody(configuration: Configuration) -> some View {
    AccessibilityStackedLabeledContent(configuration: configuration)
  }
}

extension LabeledContentStyle where Self == AccessibilityStackedLabeledContentStyle {
  static var stackedAtAccessibilitySizes: AccessibilityStackedLabeledContentStyle {
    AccessibilityStackedLabeledContentStyle()
  }
}

private struct AccessibilityStackedLabeledContent: View {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  let configuration: LabeledContentStyleConfiguration

  var body: some View {
    if dynamicTypeSize.isAccessibilitySize {
      VStack(alignment: .leading, spacing: 24) {
        configuration.label
        configuration.content
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    } else {
      HStack {
        configuration.label
        Spacer()
        configuration.content
      }
    }
  }
}
