// Copyright Justin Bishop, 2026

import Foundation
public import PodHavenData
import PodHavenKit

// Tests open an in-memory queue, and the PodHavenDatabase test plan runs the database suites again
// on the file-backed pool that production opens.
public enum TestDatabase {
  public static func make() -> AppDB {
    switch ProcessInfo.processInfo.environment["PODHAVEN_TEST_DATABASE"] {
    case nil: return AppDB.inMemory()
    case "pool": return AppDB.onDisk(at: TestFiles.uniqueURL())
    case let kind?: Assert.fatal("Unknown PODHAVEN_TEST_DATABASE: \(kind)")
    }
  }
}
