// Copyright Justin Bishop, 2027

import FactoryKit
import GRDB
import PodHavenData
import SQLite3
import Testing

// Statements cached on the writer and an open reader, for a release of the test's database pool to
// free.
public struct FilledConnections: Sendable {
  private let reader: String
  private let writerStatementBytes: Int32

  public init() async throws {
    try await Container.shared.appDB().unsafeTestDB
      .writeWithoutTransaction { db in
        for value in 0..<50 { _ = try db.cachedStatement(sql: "SELECT \(value)") }
      }
    reader = try await Self.readerDescription()
    writerStatementBytes = try await Self.writerStatementBytes()
  }

  public func expectReleased() async throws {
    let writerStatementBytes = try await Self.writerStatementBytes()
    #expect(try await !isReaderOpen())
    #expect(writerStatementBytes < self.writerStatementBytes / 2)
  }

  // A reader the pool opens anew has a new description.
  public func isReaderOpen() async throws -> Bool {
    try await Self.readerDescription() == reader
  }

  private static func readerDescription() async throws -> String {
    try await Container.shared.appDB().reader.read { db in db.description }
  }

  private static func writerStatementBytes() async throws -> Int32 {
    let (status, bytes) = try await Container.shared.appDB().unsafeTestDB
      .writeWithoutTransaction { db in
        var current: Int32 = 0
        var highwater: Int32 = 0
        let status = unsafe sqlite3_db_status(
          db.sqliteConnection,
          SQLITE_DBSTATUS_STMT_USED,
          &current,
          &highwater,
          0
        )
        return (status, current)
      }
    #expect(status == SQLITE_OK)
    return bytes
  }
}
