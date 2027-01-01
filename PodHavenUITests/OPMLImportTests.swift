// Copyright Justin Bishop, 2027

import XCTest

final class OPMLImportTests: XCTestCase {
  // Two podcasts to import, one whose feed is missing, and an entry with no feed.
  private static let list = """
    <?xml version="1.0" encoding="UTF-8"?>
    <opml version="2.0"><head><title>Sample Subscriptions</title></head><body>
    <outline type="rss" text="Garden Hour" xmlUrl="https://sample.podhaven.test/garden-hour/feed.xml"/>
    <outline type="rss" text="Night Sky" xmlUrl="https://sample.podhaven.test/night-sky/feed.xml"/>
    <outline type="rss" text="Lost Signal" xmlUrl="https://sample.podhaven.test/lost-signal/feed.xml"/>
    <outline type="rss" text="Broken"/>
    </body></opml>
    """

  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testImportingASharedList() throws {
    try importAList(into: .podHaven(.empty))
  }

  @MainActor
  func testImportingASharedListInDarkMode() throws {
    try importAList(into: .podHaven(.empty, dark: true))
  }

  @MainActor
  private func importAList(into app: XCUIApplication) throws {
    app.open(try shareList())
    XCTAssertTrue(app.staticTexts["Sample Subscriptions"].appears())
    try app.performPodHavenAudit()

    app.buttons["Import"].tapOnceItAppears()
    let done = app.buttons["Lets Go"]
    XCTAssertTrue(done.appears())
    XCTAssertTrue(app.staticTexts["Failed"].exists)
    XCTAssertTrue(app.staticTexts["Finished"].exists)
    try app.performPodHavenAudit()

    done.tap()
    app.openTab("Podcasts")
    app.open("Subscribed")
    XCTAssertTrue(app.staticTexts["Night Sky"].appears())
  }

  // Leaves the list where the share extension does, and returns the URL that opens the app on it. The
  // system's file picker, the other way in, starts on a folder that no test can fill.
  @MainActor
  private func shareList() throws -> URL {
    let file = try sharedFolder().appending(path: "shared_file_sample.opml")
    try Data(Self.list.utf8).write(to: file)
    var components = URLComponents()
    components.scheme = "podhaven-dev"
    components.host = "share"
    components.queryItems = [URLQueryItem(name: "url", value: file.absoluteString)]
    return try XCTUnwrap(components.url)
  }

  // The app group's folder, which this process, outside the group, finds among the Simulator's.
  private func sharedFolder() throws -> URL {
    var containers = URL(filePath: NSHomeDirectory())
    while containers.lastPathComponent != "Containers", containers.pathComponents.count > 1 {
      containers.deleteLastPathComponent()
    }
    let folders = try FileManager.default.contentsOfDirectory(
      at: containers.appending(path: "Shared/AppGroup"),
      includingPropertiesForKeys: nil
    )
    let group = try folders.first { folder in
      let metadata = folder.appending(path: ".com.apple.mobile_container_manager.metadata.plist")
      let identifier = try NSDictionary(contentsOf: metadata, error: ())["MCMMetadataIdentifier"]
      return identifier as? String == "group.podhaven.shared.dev"
    }
    return try XCTUnwrap(group)
  }
}
