// Copyright Justin Bishop, 2025

import SwiftUI

struct SettingsRow<Content: View>: View {
  let infoText: String
  var alignment: VerticalAlignment = .top
  @ViewBuilder let content: () -> Content

  @State private var showPopover = false
  @State private var rowWidth: CGFloat = 0

  var body: some View {
    // Read in body so a width change rebuilds the popover content.
    let popoverWidth = rowWidth * 0.75

    HStack(alignment: alignment, spacing: 16) {
      content()
      AppIcon.aboutInfo
        .imageButton {
          showPopover.toggle()
        }
        .buttonStyle(.plain)  // Necessary to keep hit target from bleeding out of row
        .popover(isPresented: $showPopover) {
          ViewThatFits(in: .vertical) {
            helpText
            ScrollView { helpText }
              .scrollBounceBehavior(.basedOnSize)
          }
          .frame(idealWidth: popoverWidth)
          .multilineTextAlignment(.leading)
          .padding()
          .presentationCompactAdaptation(.popover)
        }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .onGeometryChange(for: CGFloat.self) { geometry in
      geometry.size.width
    } action: { width in
      rowWidth = width
    }
  }

  private var helpText: some View {
    Text(infoText)
      .fixedSize(horizontal: false, vertical: true)
  }
}

#if DEBUG
#Preview("Settings rows at large text sizes") {
  Form {
    SettingsRow(infoText: SilenceSettingsHelp.text) {
      Text("Shorten Silence")
      Spacer()
    }
    SettingsRow(infoText: QuietAudioProtectionHelp.text) {
      Text("Quiet Audio Protection")
      Spacer()
    }
    SettingsRow(infoText: "The default playback speed for new episodes.") {
      HStack {
        Text("Default Playback Rate")
        Spacer()
        Text("1.0×")
          .foregroundStyle(.secondary)
      }
    }
    SettingsRow(infoText: "What the Next Track button does.") {
      Text("Next Track Behavior")
      Spacer()
    }
    SettingsRow(infoText: "Shows time remaining in episode lists.") {
      Toggle("Show Time Remaining", isOn: .constant(true))
    }
    SettingsRow(infoText: "Lets the lock screen progress bar seek.") {
      Toggle("Command Center Scrubbing", isOn: .constant(true))
        .toggleStyle(.stacked)
    }
  }
  .frame(width: 320)
  .environment(\.dynamicTypeSize, .accessibility5)
}
#endif
