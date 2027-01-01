// Copyright Justin Bishop, 2026

import XCTest

final class TabTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testEachTabOpensItsScreen() {
    let app = XCUIApplication.podHaven(.sample)
    app.expectQueue(["Planting Bulbs", "Finding Orion", "Watering Wisely"])

    app.openTab("Episodes")
    app.open("Recent Episodes")
    XCTAssertTrue(app.staticTexts["Mapping the Moon"].appears())

    app.openTab("Podcasts")
    app.open("Subscribed")
    app.open("Night Sky")
    XCTAssertTrue(app.staticTexts["Counting Meteors"].appears())

    app.openTab("Settings")
    XCTAssertTrue(app.navigationBars["Settings"].appears())

    app.openTab("Search")
    XCTAssertTrue(app.navigationBars["Top Podcasts"].appears())
    XCTAssertTrue(app.staticTexts["Garden Hour"].appears())
  }
}
