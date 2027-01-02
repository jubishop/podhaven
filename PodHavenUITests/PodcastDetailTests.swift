// Copyright Justin Bishop, 2027

import XCTest

final class PodcastDetailTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testOpeningAPodcastsDetailsAndSettings() throws {
    try openDetailsAndSettings(of: .podHaven(.sample))
  }

  @MainActor
  func testOpeningAPodcastsDetailsAndSettingsInDarkMode() throws {
    try openDetailsAndSettings(of: .podHaven(.sample, dark: true))
  }

  @MainActor
  private func openDetailsAndSettings(of app: XCUIApplication) throws {
    app.openTab("Podcasts")
    app.open("Subscribed")
    app.open("Night Sky")
    app.buttons["Show Details"].tapOnceItAppears()
    XCTAssertTrue(app.buttons["Show Episodes"].appears())
    let isDate = NSPredicate(format: "label MATCHES %@", "[0-9/]+ [0-9:]+ [AP]M")
    let inTheHeadersShadow =
      ["Weekly", "Episodes", "3"].map { app.staticTexts[$0] }
      + [app.staticTexts.matching(isDate).firstMatch]
    try app.performPodHavenAudit(measuring: inTheHeadersShadow)

    app.navigationBars.buttons["Settings"].firstMatch.tapOnceItAppears()
    XCTAssertTrue(app.staticTexts["Shorten Silence"].firstMatch.appears())
    try app.performPodHavenAudit(.longForm)

    app.swipeUp()
    // The switch in the row, which has the same name and takes no taps itself.
    app.switches["Notify New Episodes"].switches.firstMatch.tapOnceItAppears()
    app.swipeUp()
    XCTAssertTrue(app.buttons["Notifications are disabled. Tap to open Settings."].appears())
    try app.performPodHavenAudit(.longForm, covered: ["Queue All Episodes"])
  }
}
