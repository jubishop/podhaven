// Copyright Justin Bishop, 2027

import XCTest

final class SettingsTests: XCTestCase {
  // The play bar stays where the audit expects it while the settings scroll.
  private static let settings = ["shrinkPlayBarOnScroll": false]

  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testOpeningEachPage() throws {
    try openEachPage(of: .podHaven(.sample, settings: Self.settings))
  }

  @MainActor
  func testOpeningEachPageInDarkMode() throws {
    try openEachPage(of: .podHaven(.sample, settings: Self.settings, dark: true))
  }

  @MainActor
  private func openEachPage(of app: XCUIApplication) throws {
    app.openTab("Settings")

    app.open("OPML")
    XCTAssertTrue(app.navigationBars["OPML"].appears())
    try app.performPodHavenAudit()
    app.goBack(from: "OPML")

    app.open("Tags")
    XCTAssertTrue(app.navigationBars["Tags"].appears())
    try app.performPodHavenAudit()
    try addATag(in: app)
    app.goBack(from: "Tags")

    app.open("Transcription Queue")
    XCTAssertTrue(app.staticTexts["No Transcriptions"].appears())
    // In the middle of the screen, where larger type moves them as it grows.
    try app.performPodHavenAudit(
      pushedOff: ["No Transcriptions", "Episodes you choose to transcribe will appear here."]
    )
    app.goBack(from: "Transcription Queue")

    app.open("Swipe Left Actions")
    app.navigationBars["Swipe Left Actions"].buttons["Edit"].tapOnceItAppears()
    let action = app.staticTexts["Cache"]
    XCTAssertTrue(action.appears())
    try app.performPodHavenAudit(.longForm, measuring: [action])
    app.swipeUp()
    try app.performPodHavenAudit(.longForm, measuring: [action])
    app.goBack(from: "Swipe Left Actions")

    // TabTests audits the first settings, and this audits the rest.
    let last = app.descendants(matching: .any)["Privacy Policy"].firstMatch
    for _ in 0..<10 where !(last.exists && last.isHittable) {
      app.scrollDown()
      let like = app.staticTexts["Like"]
      try app.performPodHavenAudit(.longForm, measuring: like.exists ? [like] : [])
    }
    XCTAssertTrue(last.isHittable)
  }

  @MainActor
  private func addATag(in app: XCUIApplication) throws {
    app.navigationBars["Tags"].buttons["Add Tag"].tapOnceItAppears()
    let name = app.textFields["Name"]
    XCTAssertTrue(name.appears())
    try app.performPodHavenAudit()
    name.tap()
    name.typeText("Calm")
    app.navigationBars["New Tag"].buttons["Save"].tapOnceItAppears()
    XCTAssertTrue(app.staticTexts["Calm"].appears())
    try app.performPodHavenAudit()

    app.open("Calm")
    XCTAssertTrue(app.navigationBars["Edit Tag"].appears())
    try app.performPodHavenAudit()
    app.buttons["Icon"].tapOnceItAppears()
    XCTAssertTrue(app.navigationBars["Choose Icon"].appears())
    try app.performPodHavenAudit(.longForm)
    let search = app.searchFields.firstMatch
    search.tapOnceItAppears()
    search.typeText("zzz")
    let advice = app.staticTexts["Check the spelling or try a new search."]
    XCTAssertTrue(advice.appears())
    // The contrast check passes over it even in the system's gray.
    try app.performPodHavenAudit(.longForm, measuring: [advice])
    app.buttons["Close"].tapOnceItAppears()
    app.goBack(from: "Choose Icon")
    app.navigationBars["Edit Tag"].buttons["Cancel"].tapOnceItAppears()
  }
}

extension XCUIApplication {
  @MainActor
  fileprivate func goBack(from title: String) {
    navigationBars[title].buttons.firstMatch.tapOnceItAppears()
  }
}
