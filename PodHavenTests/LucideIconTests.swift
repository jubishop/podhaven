// Copyright Justin Bishop, 2026

import PodHavenData
import Testing
import UIKit

@testable import PodHaven

@Suite("of LucideIcon assets")
struct LucideIconTests {
  @Test("every icon resolves to a bundled LucideIcons asset")
  @MainActor
  func everyIconResolvesToAsset() {
    for icon in LucideIcon.allCases {
      #expect(
        UIImage(named: "LucideIcons/\(icon.rawValue)") != nil,
        "Missing asset for LucideIcon.\(icon.rawValue)"
      )
    }
  }
}
