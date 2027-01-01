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

    // Back to the list, for an episode that waits while the first transcribes.
    app.openTab("Up Next")
    app.open("Finding Orion")
    app.buttons["Transcription"].firstMatch.tapOnceItAppears()
    XCTAssertTrue(transcribe.appears())
    // Out from under the play bar.
    app.swipeUp()
    transcribe.tap()

    app.openTab("Settings")
    app.open("Transcription Queue")
    XCTAssertTrue(app.staticTexts["Planting Bulbs"].appears())
    XCTAssertTrue(app.staticTexts["Finding Orion"].appears())
    try app.performPodHavenAudit()
  }
}
