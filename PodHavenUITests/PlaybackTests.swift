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
    try app.performPodHavenAudit()

    // In the corner of the region that the audit measured, well off the small icon.
    let expand = app.buttons["Expand"]
    XCTAssertTrue(expand.appears())
    expand.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.05)).tap()
    XCTAssertTrue(app.buttons["Finish Episode"].appears())
    // The play bar behind the sheet has the same button, out of reach.
    let pause = app.buttons.matching(identifier: "Pause").allElementsBoundByIndex
      .first(where: \.isHittable)
    try XCTUnwrap(pause).tap()
    XCTAssertTrue(app.buttons["Play"].firstMatch.appears())
    let times = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "-?[0-9]+:[0-9]+"))
    let texts = [app.buttons["1.0x"]] + times.allElementsBoundByIndex
    // The sheet takes a moment to grow to fit larger type, and the check doesn't wait for it.
    try app.performPodHavenAudit(onGlass: texts, pushedOff: Set(texts.map(\.label)))
  }
}
