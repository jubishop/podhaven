// Copyright Justin Bishop, 2026

import XCTest

final class UpNextTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testQueueingAnEpisodeAndReorderingTheQueue() throws {
    let app = XCUIApplication.podHaven(.sample)
    app.openTab("Podcasts")
    app.open("Subscribed")
    app.open("Garden Hour")
    let episode = app.staticTexts["Pruning Roses"]
    XCTAssertTrue(episode.appears())
    episode.swipeRight()
    app.buttons["Queue at Bottom"].tapOnceItAppears()

    app.openTab("Up Next")
    app.expectQueue(["Planting Bulbs", "Finding Orion", "Watering Wisely", "Pruning Roses"])
    try app.performPodHavenAudit()

    app.navigationBars["Up Next"].buttons["Edit"].tapOnceItAppears()
    let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
    XCTAssertTrue(handles.firstMatch.appears())
    try app.performPodHavenAudit()
    handles.element(boundBy: 3).press(forDuration: 0.5, thenDragTo: handles.element(boundBy: 0))
    app.expectQueue(["Pruning Roses", "Planting Bulbs", "Finding Orion", "Watering Wisely"])
  }
}
