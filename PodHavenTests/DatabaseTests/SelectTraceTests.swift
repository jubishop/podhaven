// Copyright Justin Bishop, 2026

import FactoryKit
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of SelectTrace", .container)
struct SelectTraceTests {
  @Test("refuses a database pool, whose reader connections its trace can't see")
  func refusesPool() async throws {
    Container.shared.appDB.context(.test) { AppDB.onDisk(at: TestFiles.uniqueURL()) }

    try await withKnownIssue {
      _ = try await SelectTrace.during {}
    } matching: { issue in
      issue.comments.contains { $0.rawValue.contains("SelectTrace needs") }
    }
  }
}
