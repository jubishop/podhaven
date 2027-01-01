// Copyright Justin Bishop, 2026

import XCTest

final class PlaybackTests: XCTestCase {
  // The luminance of each queued episode's artwork, in order.
  private enum Artwork {
    static let green = 0.6...0.8
    static let black = 0.0...0.1
    static let white = 0.9...1.0
  }

  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testPlayingAnEpisodeInTheExpandedPlayer() throws {
    try play(in: .podHaven(.sample))
  }

  @MainActor
  func testPlayingAnEpisodeInTheExpandedPlayerInDarkMode() throws {
    try play(in: .podHaven(.sample, dark: true))
  }

  @MainActor
  private func play(in app: XCUIApplication) throws {
    app.playFromUpNext("Planting Bulbs")
    app.expectQueue(["Finding Orion", "Watering Wisely"])
    try app.performPodHavenAudit()

    // In the corner of the region that the audit measured, well off the small icon.
    let expand = app.buttons["Expand"]
    XCTAssertTrue(expand.appears())
    expand.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.05)).tap()
    let finish = app.buttons["Finish Episode"]
    XCTAssertTrue(finish.appears())
    try auditPlayer(of: app, over: Artwork.green, .full)
    try measureIconsTurnedOn(in: app)
    try auditSpeedPopover(of: app)

    finish.tap()
    app.expectQueue(["Watering Wisely"])
    try auditPlayer(of: app, over: Artwork.black, .contrast)
    try measureIconsTurnedOn(in: app)
    try auditSpeedPopover(of: app)
    try auditTranscript(["Face south after dark.", "Then look for three stars."], of: app)

    finish.tap()
    app.expectQueue([])
    try auditPlayer(of: app, over: Artwork.white, .contrast)
    try auditTranscript(["Water the roots, not the leaves.", "Then let the soil dry."], of: app)
  }

  @MainActor
  private func auditPlayer(
    of app: XCUIApplication,
    over luminance: ClosedRange<Double>,
    _ scope: AuditScope
  ) throws {
    awaitArtwork(luminance)
    if let pause = app.reachable("Pause") { pause.tap() }
    XCTAssertTrue(app.buttons["Play"].firstMatch.appears())
    let texts = texts(of: app)
    // The sheet takes a moment to grow to fit larger type, and the check doesn't wait for it.
    try app.performPodHavenAudit(scope, measuring: texts, pushedOff: Set(texts.map(\.label)))
    let icons = icons(of: app)
    XCTAssertEqual(icons.count, 10, "The player shows \(icons.map(\.label))")
    try app.expectContrast(of: icons, atLeast: 3)
  }

  // A rating and stop-after-episode have a color of their own while they are on.
  @MainActor
  private func measureIconsTurnedOn(in app: XCUIApplication) throws {
    let rate = app.buttons["Rate Episode"]
    let unrated = rate.label
    rate.tap()
    app.buttons["Love"].tapOnceItAppears()
    let rated = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label != %@", unrated),
      object: rate
    )
    XCTAssertEqual(XCTWaiter().wait(for: [rated], timeout: XCUIElement.patience), .completed)
    let stop = app.buttons["Stop After This Episode"]
    stop.tap()
    try app.expectContrast(of: [rate, stop], atLeast: 3)
    stop.tap()
  }

  @MainActor
  private func auditSpeedPopover(of app: XCUIApplication) throws {
    app.buttons["1.0x"].tap()
    let texts = ["Adjust Playback Speed", "0.8x", "2.0x"].map { app.staticTexts[$0] }
    XCTAssertTrue(texts.allSatisfy { $0.appears() })
    try app.performPodHavenAudit(.contrast, measuring: texts)
    app.otherElements["PopoverDismissRegion"].firstMatch.tap()
    XCTAssertTrue(texts[0].waitForNonExistence(timeout: XCUIElement.patience))
  }

  // Opens the transcript, whose first line is the one being played, and closes it again.
  @MainActor
  private func auditTranscript(_ transcript: [String], of app: XCUIApplication) throws {
    // The play bar behind the sheet has the same button, out of reach.
    try XCTUnwrap(app.reachable("Expand")).tap()
    let lines = transcript.map { app.staticTexts[$0] }
    XCTAssertTrue(lines.allSatisfy { $0.appears() })
    try app.performPodHavenAudit(.contrast, measuring: lines + texts(of: app))
    try XCTUnwrap(app.reachable("Expand")).tap()
    XCTAssertTrue(lines[0].waitForNonExistence(timeout: XCUIElement.patience))
  }

  // The player's icons, all on glass. A disabled one is dim on purpose, such as Transcribe once the
  // episode has a transcript.
  @MainActor
  private func icons(of app: XCUIApplication) -> [XCUIElement] {
    app.buttons.allElementsBoundByIndex.filter {
      $0.isHittable && $0.isEnabled && !["1.0x", "Sheet Grabber"].contains($0.label)
    }
  }

  // The player's texts, all on glass.
  @MainActor
  private func texts(of app: XCUIApplication) -> [XCUIElement] {
    let times = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "-?[0-9]+:[0-9]+"))
    return [app.buttons["1.0x"]] + times.allElementsBoundByIndex
  }

  // Waits for the artwork that fills the sheet, which shows alone near the bottom of the screen.
  @MainActor
  private func awaitArtwork(_ luminance: ClosedRange<Double>) {
    let matches = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        MainActor.assumeIsolated {
          do {
            let pixels = try Pixels(XCUIScreen.main.screenshot())
            return luminance.contains(
              Pixels.luminance(pixels[pixels.width / 2, pixels.height * 97 / 100])
            )
          } catch { return false }
        }
      },
      object: nil
    )
    let result = XCTWaiter().wait(for: [matches], timeout: XCUIElement.patience)
    XCTAssertEqual(result, .completed, "No artwork of luminance \(luminance) appeared")
  }
}

extension XCUIApplication {
  // The button of this name that a sheet doesn't cover.
  @MainActor
  fileprivate func reachable(_ name: String) -> XCUIElement? {
    buttons.matching(identifier: name).allElementsBoundByIndex.first(where: \.isHittable)
  }
}
