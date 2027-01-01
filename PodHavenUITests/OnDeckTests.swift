// Copyright Justin Bishop, 2026

import XCTest

// The card at the top of Up Next, which has its swipe actions although it is outside the list.
final class OnDeckTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testSwipingTheCardForItsActionsAndTappingIt() throws {
    let app = XCUIApplication.podHaven(.sample, settings: ["showNowPlayingInUpNext": true])
    app.playFromUpNext("Planting Bulbs")
    app.expectQueue(["Finding Orion", "Watering Wisely"])
    // The card comes before the list, which also shows the episode once it is queued.
    let card = app.staticTexts["Planting Bulbs"].firstMatch
    XCTAssertTrue(card.appears())
    try app.performPodHavenAudit()

    card.swipeLeft()
    app.buttons["Rate Episode"].tapOnceItAppears()
    app.buttons["Love"].tapOnceItAppears()
    XCTAssertTrue(app.images["Love"].appears())

    card.swipeRight()
    app.buttons["Queue at Bottom"].tapOnceItAppears()
    app.expectQueue(["Finding Orion", "Watering Wisely", "Planting Bulbs"])

    card.tap()
    XCTAssertTrue(app.buttons["Garden Hour"].appears())
    try app.performPodHavenAudit()
  }
}
