// Copyright Justin Bishop, 2026

import XCTest

final class SubscribeTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testSubscribingToAPodcastFoundInSearch() {
    let app = XCUIApplication.podHaven(.empty)
    app.openTab("Search")
    let field = app.searchFields.firstMatch
    field.tapOnceItAppears()
    field.typeText("Kitchen")
    // A banner comes and goes above the results, and the row's middle stays on the row either way.
    app.cells.containing(.staticText, identifier: "Kitchen Table").firstMatch.tapOnceItAppears()
    XCTAssertTrue(app.staticTexts["Baking Bread"].appears())

    app.buttons["Subscription"].firstMatch.tapOnceItAppears()
    app.buttons["Subscribe"].tapOnceItAppears()

    app.openTab("Podcasts")
    app.open("Subscribed")
    app.open("Kitchen Table")
    XCTAssertTrue(app.staticTexts["Sharpening Knives"].appears())
  }
}
