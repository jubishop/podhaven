// Copyright Justin Bishop, 2026

import Foundation
import PodHavenKitTesting
import SwiftUI
import Testing

@testable import PodHaven

@Suite("of ProgressBar tests", .container)
struct ProgressBarTests {
  @Test(
    "a value's position is its share of the range, clamped to the range",
    arguments: [(0.0, 0.0), (25.0, 0.25), (100.0, 1.0), (150.0, 1.0), (-10.0, 0.0)]
  )
  func positionWithinRange(value: Double, expected: Double) {
    #expect(ProgressBar.fraction(of: value, in: 0...100) == expected)
  }

  // Regression: markers divided by the range's width, so an unknown (zero)
  // duration placed them at a non-finite position.
  @Test("a zero-width range places every value at the start", arguments: [0.0, 30.0])
  func zeroWidthRange(value: Double) {
    #expect(ProgressBar.fraction(of: value, in: 0...0) == 0)
  }

  @Test(
    "the furthest position's mark is taller than a chapter's, and a blue with 3:1 contrast",
    arguments: [ColorScheme.light, .dark],
    [false, true]
  )
  @MainActor func furthestPositionStandsOut(scheme: ColorScheme, isDragging: Bool) throws {
    // The bar's glass as a screenshot showed it, over the artwork that leaves it nearest to the mark: pure
    // green in dark mode, and black in light mode.
    let glass =
      scheme == .dark
      ? Color(red: 0, green: 0.459, blue: 0) : Color(red: 0.588, green: 0.588, blue: 0.588)
    let bar = ProgressBar(
      value: .constant(10),
      isDragging: .constant(isDragging),
      range: 0...100,
      animationDuration: 0,
      tickMarks: [50],
      maxPlaybackTime: 75
    )
    let size = CGSize(width: 200, height: 40)
    let renderer = ImageRenderer(
      content: bar.frame(width: size.width, height: size.height).background(glass)
        .environment(\.colorScheme, scheme)
    )
    let image = try #require(renderer.cgImage)
    let chapter = try Mark(at: 100, in: image)
    let furthest = try Mark(at: 150, in: image)

    #expect(furthest.height == chapter.height + 6)
    #expect(furthest.contrast >= 3, "\(furthest.contrast)")
    #expect(furthest.blueness > 0.2, "\(furthest.blueness)")
    #expect(chapter.blueness == 0)
  }
}

// What a one-point column of the bar shows of the mark there, at one pixel a point.
private struct Mark {
  let height: Int
  // WCAG's contrast ratio between the mark and the glass.
  let contrast: Double
  // How much more blue than red it has.
  let blueness: Double

  init(at x: Int, in image: CGImage) throws {
    let (width, rows) = (image.width, image.height)
    var bytes = [UInt8](repeating: 0, count: width * rows * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer in
      guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
        let context = unsafe CGContext(
          data: buffer.baseAddress,
          width: width,
          height: rows,
          bitsPerComponent: 8,
          bytesPerRow: width * 4,
          space: sRGB,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: rows))
      return true
    }
    try #require(drawn, "Couldn't read the rendered bar")

    let column = (0..<rows)
      .map { y in
        bytes[(y * width + x) * 4..<(y * width + x) * 4 + 3].map { Double($0) / 255 }
      }
    let glass = try #require(column.first)
    let mark = column[rows / 2]
    height = column.count { $0 != glass }
    blueness = mark[2] - mark[0]
    let luminances = [glass, mark].map(Self.luminance).sorted()
    contrast = (luminances[1] + 0.05) / (luminances[0] + 0.05)
  }

  private static func luminance(_ sRGB: [Double]) -> Double {
    let linear = sRGB.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
  }
}
