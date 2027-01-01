// Copyright Justin Bishop, 2027

import XCTest

final class TranscriptionTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testTranscribingAnEpisode() throws {
    try transcribe(in: .podHaven(.sample))
  }

  @MainActor
  func testTranscribingAnEpisodeInDarkMode() throws {
    try transcribe(in: .podHaven(.sample, dark: true))
  }

  @MainActor
  private func transcribe(in app: XCUIApplication) throws {
    app.open("Planting Bulbs")
    app.buttons["Transcription"].firstMatch.tapOnceItAppears()
    // The toolbar has the same button.
    let transcribe = app.scrollViews.buttons["Transcribe"]
    XCTAssertTrue(transcribe.appears())
    app.swipeUp()
    let recommendation: Set = ["Recommendation", "Pending"]
    try app.performPodHavenAudit(pushedOff: recommendation)

    transcribe.tap()
    XCTAssertTrue(app.buttons["Discard Progress"].appears())
    try app.performPodHavenAudit(pushedOff: recommendation)

    app.openTab("Settings")
    app.open("Transcription Queue")
    XCTAssertTrue(app.staticTexts["Planting Bulbs"].appears())
    try app.performPodHavenAudit()
  }
}
