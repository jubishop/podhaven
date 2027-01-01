// Copyright Justin Bishop, 2026

import GRDB
import PodHavenKit

@testable import PodHaven

// GRDB reports every committed write transaction, including an empty one.
final class CommitCounter: TransactionObserver, Sendable {
  private let count = ThreadSafe(0)

  func callAsFunction() -> Int { count() }
  func observes(eventsOfKind _: DatabaseEventKind) -> Bool { false }
  func databaseDidChange(with _: DatabaseEvent) {}
  func databaseDidCommit(_: Database) { count { $0 += 1 } }
  func databaseDidRollback(_: Database) {}
}
