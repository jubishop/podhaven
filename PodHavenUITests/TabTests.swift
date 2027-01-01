// Copyright Justin Bishop, 2026

import XCTest

final class TabTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testEachTabOpensItsScreen() throws {
    try openEachTab(of: .podHaven(.sample))
  }

  @MainActor
  func testEachTabInDarkMode() throws {
    try openEachTab(of: .podHaven(.sample, dark: true))
  }

  @MainActor
  private func openEachTab(of app: XCUIApplication) throws {
    app.expectQueue(["Planting Bulbs", "Finding Orion", "Watering Wisely"])
    try app.performPodHavenAudit()

    app.openTab("Episodes")
    XCTAssertTrue(app.staticTexts["Recent Episodes"].appears())
    try app.performPodHavenAudit()
    app.open("Recent Episodes")
    XCTAssertTrue(app.staticTexts["Mapping the Moon"].appears())
    try app.performPodHavenAudit()

    app.openTab("Podcasts")
    XCTAssertTrue(app.staticTexts["Subscribed"].appears())
    try app.performPodHavenAudit()
    app.open("Subscribed")
    XCTAssertTrue(app.staticTexts["Night Sky"].appears())
    try app.performPodHavenAudit()
    app.open("Night Sky")
    XCTAssertTrue(app.staticTexts["Counting Meteors"].appears())
    try app.performPodHavenAudit()

    app.openTab("Settings")
    XCTAssertTrue(app.navigationBars["Settings"].appears())
    try app.performPodHavenAudit(pushedOff: ["Quiet Audio Protection"])

    app.openTab("Search")
    XCTAssertTrue(app.navigationBars["Top Podcasts"].appears())
    XCTAssertTrue(app.staticTexts["Garden Hour"].appears())
    try app.performPodHavenAudit(
      measuring: [app.buttons["Top Podcasts"], app.buttons["Arts"]].map(\.staticTexts.firstMatch)
    )
  }
}
