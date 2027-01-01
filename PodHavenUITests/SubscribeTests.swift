// Copyright Justin Bishop, 2026

import XCTest

final class SubscribeTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testSubscribingToAPodcastFoundInSearch() throws {
    let app = XCUIApplication.podHaven(.empty)
    app.openTab("Search")
    let field = app.searchFields.firstMatch
    field.tapOnceItAppears()
    field.typeText("Kitchen")
    XCTAssertTrue(app.staticTexts["Kitchen Table"].appears())
    try app.performPodHavenAudit()
    // A banner comes and goes above the results, and the row's middle stays on the row either way.
    app.cells.containing(.staticText, identifier: "Kitchen Table").firstMatch.tapOnceItAppears()
    XCTAssertTrue(app.staticTexts["Baking Bread"].appears())
    try app.performPodHavenAudit()

    app.buttons["Subscription"].firstMatch.tapOnceItAppears()
    app.buttons["Subscribe"].tapOnceItAppears()

    app.openTab("Podcasts")
    app.open("Subscribed")
    app.open("Kitchen Table")
    XCTAssertTrue(app.staticTexts["Sharpening Knives"].appears())
    try app.performPodHavenAudit()
  }
}
