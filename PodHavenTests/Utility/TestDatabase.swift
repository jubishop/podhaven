// Copyright Justin Bishop, 2026

import Foundation

@testable import PodHaven

// Tests open an in-memory queue, and bin/test-all runs the database suites again on the
// file-backed pool that production opens.
enum TestDatabase {
  static func make() -> AppDB {
    switch ProcessInfo.processInfo.environment["PODHAVEN_TEST_DATABASE"] {
    case nil: return AppDB.inMemory()
    case "pool":
      _ = raiseOpenFileLimit
      return AppDB.onDisk(at: TestFiles.uniqueURL())
    case let kind?: Assert.fatal("Unknown PODHAVEN_TEST_DATABASE: \(kind)")
    }
  }

  // Each test's container outlives the test, keeping its pool's files open until the process
  // exits, so the default open-file limit runs out as pool tests accumulate.
  private static let raiseOpenFileLimit: Void = {
    var limit = rlimit()
    guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else {
      Assert.fatal("Failed to read the open-file limit: errno \(errno)")
    }
    limit.rlim_cur = min(limit.rlim_max, rlim_t(OPEN_MAX))
    guard setrlimit(RLIMIT_NOFILE, &limit) == 0 else {
      Assert.fatal("Failed to raise the open-file limit to \(limit.rlim_cur): errno \(errno)")
    }
  }()
}
