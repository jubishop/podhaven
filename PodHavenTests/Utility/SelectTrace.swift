// Copyright Justin Bishop, 2026

import FactoryKit
import GRDB

@testable import PodHaven

// Records the test database's SELECTs while an operation runs, with each
// statement's result columns, so tests can assert which columns a read fetched.
enum SelectTrace {
  struct Selects {
    let sql: [String]
    let columns: [[String]]

    var readsEpisodes: Bool { sql.contains { $0.contains("\"episode\"") } }
    var selectsTranscript: Bool {
      columns.contains { $0.contains(Episode.Columns.transcript.name) }
    }
  }

  static func during<T>(_ body: () async throws -> T) async throws -> (T, Selects) {
    let database = Container.shared.appDB().unsafeTestDB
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
