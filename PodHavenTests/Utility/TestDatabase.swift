// Copyright Justin Bishop, 2026

import Foundation
import PodHavenKit
import PodHavenKitTesting

@testable import PodHaven

// Tests open an in-memory queue, and the PodHavenDatabase test plan runs the database suites again
// on the file-backed pool that production opens.
enum TestDatabase {
  static func make() -> AppDB {
    switch ProcessInfo.processInfo.environment["PODHAVEN_TEST_DATABASE"] {
    case nil: return AppDB.inMemory()
    case "pool": return AppDB.onDisk(at: TestFiles.uniqueURL())
    case let kind?: Assert.fatal("Unknown PODHAVEN_TEST_DATABASE: \(kind)")
    }
  }
}
