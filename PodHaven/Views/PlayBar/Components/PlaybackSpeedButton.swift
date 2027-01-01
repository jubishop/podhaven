// Copyright Justin Bishop, 2025

import PodHavenKit
import SwiftUI

struct PlaybackSpeedButton: View {
  @Environment(\.colorScheme) private var colorScheme

  @Binding var rate: Float
  @Binding var isShowingPopover: Bool

  let containerWidth: CGFloat

  var body: some View {
    Button {
      isShowingPopover = true
    } label: {
      Text("\(formatRate(rate))x")
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(Color.primary)
    }
    .keyboardSafe($isShowingPopover) { button, isPresented in
      button.popover(
        isPresented: isPresented,
        attachmentAnchor: .point(.trailing),
        arrowEdge: .leading
      ) {
        VStack(spacing: 8) {
          Text("Adjust Playback Speed")
            .font(.subheadline)
            .foregroundStyle(.muted)
            .minimumScaleFactor(0.5)

          Slider(
            value: $rate,
            in: 0.8...2.0,
            step: 0.1
          ) {
            Text("Playback Speed")
          } minimumValueLabel: {
            Text("0.8x")
              .font(.caption)
              .foregroundStyle(.muted)
              .lineLimit(1)
              .minimumScaleFactor(0.5)
          } maximumValueLabel: {
            Text("2.0x")
              .font(.caption)
              .foregroundStyle(.muted)
              .lineLimit(1)
              .minimumScaleFactor(0.5)
          }
        }
        .padding()
        .frame(idealWidth: containerWidth * 2.0 / 3.0)
        // Dark mode's pale text needs more than the popover's glass over light or vivid artwork. The
        // popover clips its content rounder than the glass, so a layer to its edges would leave gaps.
        .background {
          RoundedRectangle(cornerRadius: 30)
            .inset(by: 8)
            .fill(.black.opacity(colorScheme == .dark ? 0.55 : 0))
        }
        .presentationCompactAdaptation(.popover)
      }
    }
  }

  private func formatRate(_ rate: Float) -> String {
    Double(rate).formatted(decimalPlaces: 1)
  }
}
