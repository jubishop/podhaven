// Copyright Justin Bishop, 2025

import Foundation
import PodHavenData
import PodHavenKit
import SwiftUI

struct ProgressBar: View {
  @Environment(\.colorScheme) private var colorScheme
  @Binding var value: Double
  @Binding var isDragging: Bool
  let range: ClosedRange<Double>
  let animationDuration: Double
  var tickMarks: [Double]?
  var maxPlaybackTime: Double?
  let normalHeight: CGFloat = 4
  let dragHeight: CGFloat = 12
  let touchHeight: CGFloat = 36

  private var currentHeight: CGFloat { isDragging ? dragHeight : normalHeight }

  // A value's position along the bar, from 0 at the start to 1 at the end.
  nonisolated static func fraction(of value: Double, in range: ClosedRange<Double>) -> Double {
    guard range.upperBound > range.lowerBound else { return 0 }
    return (value.clamped(to: range) - range.lowerBound) / (range.upperBound - range.lowerBound)
  }

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        // Background track
        RoundedRectangle(cornerRadius: currentHeight / 2)
          .fill(Color.primary.opacity(0.3))
          .frame(height: currentHeight)

        // Progress track
        RoundedRectangle(cornerRadius: currentHeight / 2)
          .fill(Color.primary)
          .frame(
            width: max(0, CGFloat(Self.fraction(of: value, in: range)) * geometry.size.width),
            height: currentHeight
          )

        // Tick marks
        if let tickMarks {
          ForEach(tickMarks, id: \.self) { time in
            marker(
              at: time,
              containerWidth: geometry.size.width,
              color: .primary,
              height: currentHeight + 4
            )
          }
        }

        if let maxPlaybackTime {
          marker(
            at: maxPlaybackTime,
            containerWidth: geometry.size.width,
            color: AppIconBackdrop.progressBarGlass.shade(of: .accentColor, for: colorScheme),
            height: currentHeight + 10
          )
        }
      }
      .frame(maxHeight: .infinity, alignment: .center)
      .contentShape(Rectangle().size(width: .infinity, height: touchHeight))
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { gestureValue in
            if !isDragging {
              isDragging = true
            }

            let clampedX = gestureValue.location.x.clamped(to: 0...geometry.size.width)
            let newProgress = clampedX / geometry.size.width
            let newValue = range.lowerBound + (newProgress * (range.upperBound - range.lowerBound))
            value = newValue
          }
          .onEnded { _ in
            isDragging = false
          }
      )
    }
    .frame(height: dragHeight)
    .motionAnimation(.easeInOut(duration: animationDuration), value: isDragging)
  }

  // MARK: - Markers

  private func marker(
    at time: Double,
    containerWidth: CGFloat,
    color: Color,
    height: CGFloat
  ) -> some View {
    let markerWidth: CGFloat = 2
    let position = Self.fraction(of: time, in: range)

    return RoundedRectangle(cornerRadius: markerWidth / 2)
      .fill(color)
      .frame(width: markerWidth, height: height)
      .position(x: CGFloat(position) * containerWidth, y: dragHeight / 2)
  }
}
