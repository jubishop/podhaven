// Copyright Justin Bishop, 2026

import PodHavenKit
import PodHavenKitTesting
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("of swipe button icon tests", .container, .timeLimit(.minutes(5)))
@MainActor struct SwipeButtonIconTests {
  // Outside a List, a swipe action's button fills its background with its tint, as a prominent
  // button does.
  @Test("a swipe button's icon stands out from its tint", arguments: [ColorScheme.light, .dark])
  func iconStandsOutFromTint(appearance: ColorScheme) async throws {
    let host = TestHostingController(
      rootView: AppIcon.queueAtTop.swipeButton {}
        .buttonStyle(.borderedProminent)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .environment(\.colorScheme, appearance)
    )
    host.overrideUserInterfaceStyle = appearance == .dark ? .dark : .light
    host.traitOverrides.activeAppearance = .active
    try await withHostedTestWindow(host, size: CGSize(width: 100, height: 100)) { window in
      let button = UIGraphicsImageRenderer(bounds: window.bounds)
        .image { _ in
          _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
      Attachment.record(try #require(button.pngData()), named: "swipe-button.png")

      // Smaller than the button's background, and larger than the icon's strokes.
      let center = CGRect(x: 40, y: 40, width: 20, height: 20)
      let contrast = try Self.contrast(of: button, in: center)
      #expect(contrast > 0.3, "The icon blends into the button: \(contrast)")
    }
  }

  // The largest difference in any one color channel between two pixels, from 0 to 1.
  private static func contrast(of image: UIImage, in rect: CGRect) throws -> Double {
    let scale = image.scale
    let pixelRect = CGRect(
      x: rect.minX * scale,
      y: rect.minY * scale,
      width: rect.width * scale,
      height: rect.height * scale
    )
    let cropped = try #require(image.cgImage?.cropping(to: pixelRect))
    var pixels = [UInt8](repeating: 0, count: cropped.width * cropped.height * 4)
    try pixels.withUnsafeMutableBytes { bytes in
      let context = try #require(
        unsafe CGContext(
          data: bytes.baseAddress,
          width: cropped.width,
          height: cropped.height,
          bitsPerComponent: 8,
          bytesPerRow: cropped.width * 4,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
      )
      context.draw(
        cropped,
        in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height)
      )
    }
    let ranges = (0..<3)
      .map { channel in
        let values = stride(from: channel, to: pixels.count, by: 4).map { pixels[$0] }
        return Double((values.max() ?? 0) - (values.min() ?? 0)) / 255
      }
    return ranges.max() ?? 0
  }
}
