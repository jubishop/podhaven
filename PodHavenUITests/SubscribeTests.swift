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

  @MainActor
  func testOpeningAPodcastByItsFeedURL() throws {
    try openByFeedURL(in: .podHaven(.empty))
  }

  @MainActor
  func testOpeningAPodcastByItsFeedURLInDarkMode() throws {
    try openByFeedURL(in: .podHaven(.empty, dark: true))
  }

  @MainActor
  private func openByFeedURL(in app: XCUIApplication) throws {
    app.openTab("Search")
    app.buttons["Add Feed URL"].firstMatch.tapOnceItAppears()
    let field = app.textFields.firstMatch
    field.tapOnceItAppears()
    field.typeText("https://sample.podhaven.test/kitchen-table/feed.xml")
    XCTAssertTrue(app.staticTexts["Kitchen Table"].appears())
    try app.performPodHavenAudit()

    app.buttons["Subscribe"].tapOnceItAppears()
    XCTAssertTrue(app.staticTexts["Baking Bread"].appears())

    app.openTab("Podcasts")
    app.open("Subscribed")
    XCTAssertTrue(app.staticTexts["Kitchen Table"].appears())
  }

  // The field grows as the user types, and in the largest type it reaches below the keyboard's top.
  @MainActor
  func testTypingAFeedURLInTheLargestType() {
    let app = XCUIApplication.podHaven(.empty, largeType: true)
    app.openTab("Search")
    app.buttons["Add Feed URL"].firstMatch.tapOnceItAppears()
    let field = app.textFields.firstMatch
    field.tapOnceItAppears()
    field.typeText("https://sample.podhaven.test/kitchen-table/feed.xml")
    XCTAssertTrue(app.staticTexts["Kitchen Table"].appears())
    // A frame has only the part that shows. The URL takes five lines of about 60 points.
    XCTAssertGreaterThan(field.frame.height, 250)
  }
}
