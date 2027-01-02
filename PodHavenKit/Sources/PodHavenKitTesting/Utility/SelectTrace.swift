// Copyright Justin Bishop, 2026

import FactoryKit
import GRDB
import PodHavenData
import PodHavenKit
import Testing

// Records the test database's SELECTs while an operation runs, with each
// statement's result columns, so tests can assert which columns a read fetched.
// A trace sees only its own connection, so this needs the default queue: a pool
// serves reads from reader connections it can't see.
public enum SelectTrace {
  public struct Selects {
    public let sql: [String]
    public let columns: [[String]]

    public var readsEpisodes: Bool { sql.contains { $0.contains("\"episode\"") } }
    public var selectsTranscript: Bool {
      columns.contains { $0.contains(Episode.Columns.transcript.name) }
    }
  }

  public static func during<T>(_ body: () async throws -> T) async throws -> (T, Selects) {
    let database = try #require(
      Container.shared.appDB().unsafeTestDB as? DatabaseQueue,
      "SelectTrace needs the default DatabaseQueue; a pool's reader connections go untraced"
    )
    let sql = ThreadSafe<[String]>([])
    try await database.write { db in
      db.trace { event in
        guard case .statement(let statement) = event, statement.sql.hasPrefix("SELECT")
        else { return }
        sql { $0.append(statement.sql) }
      }
    }
    let value = try await body()
    let columns = try await database.write { db in
      db.trace(options: [])
      return try sql().map { try db.makeStatement(sql: $0).columnNames }
    }
    return (value, Selects(sql: sql(), columns: columns))
  }
}
