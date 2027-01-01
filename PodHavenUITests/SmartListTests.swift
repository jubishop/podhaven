// Copyright Justin Bishop, 2026

import XCTest

final class SmartListTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testEditingASmartListChangesWhatItShows() throws {
    let app = XCUIApplication.podHaven(.sample)
    app.openTab("Episodes")
    app.open("Recent Episodes")
    XCTAssertTrue(app.staticTexts["Planting Bulbs"].appears())
    try app.performPodHavenAudit()

    app.buttons["Edit Smart List"].tapOnceItAppears()
    XCTAssertTrue(app.navigationBars["Edit Smart List"].appears())
    app.buttons["Add Condition"].tapOnceItAppears()
    let text = app.textFields["Text"]
    XCTAssertTrue(text.appears())
    try app.performPodHavenAudit(
      pushedOff: [
        "When enabled, episodes in this list will always display the podcast artwork instead of the "
          + "episode-specific artwork.",
        "Conditions", "Enter text to match",
      ]
    )
    text.tap()
    text.typeText("Orion")
    app.navigationBars["Edit Smart List"].buttons["Save"].tap()

    XCTAssertTrue(
      app.staticTexts["Planting Bulbs"].waitForNonExistence(timeout: XCUIElement.patience)
    )
    XCTAssertTrue(app.staticTexts["Finding Orion"].exists)
  }
}
