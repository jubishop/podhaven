// Copyright Justin Bishop, 2026

import XCTest

final class PlaybackTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testPlayingAnEpisodeInTheExpandedPlayer() throws {
    let app = XCUIApplication.podHaven(.sample)
    app.playFromUpNext("Planting Bulbs")
    app.expectQueue(["Finding Orion", "Watering Wisely"])

    app.buttons["Expand"].tapOnceItAppears()
    XCTAssertTrue(app.buttons["Finish Episode"].appears())
    // The play bar behind the sheet has the same button, out of reach.
    let pause = app.buttons.matching(identifier: "Pause").allElementsBoundByIndex
      .first(where: \.isHittable)
    try XCTUnwrap(pause).tap()
    XCTAssertTrue(app.buttons["Play"].firstMatch.appears())
  }
}
