// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenKit
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of UserSettings tests", .container)
struct UserSettingsTests {
  @Test("Recommendation Diversity is Focused until the user chooses")
  func recommendationDiversityDefaultsToFocused() {
    #expect(Container.shared.userSettings().recommendationDeconeMode == .focused)
  }

  @Test("a stored Exploratory choice is kept")
  func storedExploratoryIsKept() {
    // The bytes shipped versions store for Exploratory.
    Container.shared.standardDefaults()
      .set(Data(#""Exploratory""#.utf8), forKey: "recommendationDeconeMode")

    #expect(Container.shared.userSettings().recommendationDeconeMode == .exploratory)
  }
}
