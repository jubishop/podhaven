// Copyright Justin Bishop, 2026

public import GRDB
import PodHavenKit

// GRDB reports every committed write transaction, including an empty one.
public final class CommitCounter: TransactionObserver, Sendable {
  private let count = ThreadSafe(0)

  public init() {}

  public func callAsFunction() -> Int { count() }
  public func observes(eventsOfKind _: DatabaseEventKind) -> Bool { false }
  public func databaseDidChange(with _: DatabaseEvent) {}
  public func databaseDidCommit(_: Database) { count { $0 += 1 } }
  public func databaseDidRollback(_: Database) {}
}
