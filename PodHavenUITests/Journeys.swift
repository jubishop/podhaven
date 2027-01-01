// Copyright Justin Bishop, 2026

import XCTest

// The titles of PodHaven Dev's made-up episodes and podcasts.
enum SampleTitles {
  static let episodes = [
    "Planting Bulbs", "Watering Wisely", "Pruning Roses", "Finding Orion", "Counting Meteors",
    "Mapping the Moon", "Baking Bread", "Sharpening Knives",
  ]
  static let podcasts = ["Garden Hour", "Night Sky", "Kitchen Table"]
}

// Steps the UI tests share, on PodHaven Dev's made-up data in the Simulator.
extension XCUIApplication {
  // What PodHaven Dev starts with: nothing, or the podcasts Garden Hour and Night Sky, with
  // Planting Bulbs, Finding Orion, and Watering Wisely queued in that order. A search can find
  // Kitchen Table too.
  enum Library: String {
    case empty
    case sample
  }

  // Launches PodHaven Dev with its default settings, except those that `settings` names.
  @MainActor
  static func podHaven(_ library: Library, settings: [String: Bool] = [:]) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchEnvironment["PODHAVEN_UI_TEST"] = library.rawValue
    // The Simulator's Thread Performance Checker reports a priority inversion where a database read
    // takes a connection from GRDB's pool, even while the pool has free ones and nothing waits.
    if let falseReports = Bundle(for: TabTests.self)
      .path(forResource: "PerformanceCheckerFalseReports", ofType: "txt")
    {
      app.launchEnvironment["PERFC_SUPPRESSION_FILE"] = falseReports
    } else {
      XCTFail("The bundle lacks the performance checker's false reports")
    }
    // The app stores a setting as JSON data, which a launch argument spells in hexadecimal.
    app.launchArguments = settings.flatMap { name, value in
      ["-\(name)", "<\(Data("\(value)".utf8).map { String($0, radix: 16) }.joined())>"]
    }
    app.launch()
    XCTAssertTrue(app.navigationBars["Up Next"].appears())
    return app
  }

  @MainActor
  func openTab(_ name: String) {
    tabBars.buttons[name].firstMatch.tap()
  }

  // Opens an episode, a podcast, or a list by the title it shows.
  @MainActor
  func open(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
    staticTexts[title].firstMatch.tapOnceItAppears(file: file, line: line)
  }

  // MARK: - Up Next

  // The titles of the rows in Up Next, from the top.
  @MainActor
  var queue: [String] {
    collectionViews.staticTexts
      .matching(NSPredicate(format: "label IN %@", SampleTitles.episodes))
      .allElementsBoundByIndex
      .sorted { $0.frame.minY < $1.frame.minY }
      .map(\.label)
  }

  @MainActor
  func expectQueue(_ titles: [String], file: StaticString = #filePath, line: UInt = #line) {
    guard queue != titles else { return }
    let matches = XCTNSPredicateExpectation(
      predicate: NSPredicate { app, _ in
        MainActor.assumeIsolated { (app as? XCUIApplication)?.queue == titles }
      },
      object: self
    )
    let result = XCTWaiter().wait(for: [matches], timeout: XCUIElement.patience)
    XCTAssertEqual(result, .completed, "Up Next shows \(queue)", file: file, line: line)
  }

  // Plays an episode in Up Next, which takes it off the queue.
  @MainActor
  func playFromUpNext(_ title: String) {
    staticTexts[title].firstMatch.swipeLeft()
    buttons["Play Now"].tapOnceItAppears()
    XCTAssertTrue(buttons["Pause"].firstMatch.appears())
  }
}

extension XCUIElement {
  // Long enough for a busy Mac, since a wait ends once its condition holds.
  static let patience: TimeInterval = 30

  // Looks at once, since waitForExistence first looks after a second.
  @MainActor
  func appears() -> Bool { exists || waitForExistence(timeout: Self.patience) }

  @MainActor
  func tapOnceItAppears(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(appears(), "\(self) never appeared", file: file, line: line)
    tap()
  }
}
