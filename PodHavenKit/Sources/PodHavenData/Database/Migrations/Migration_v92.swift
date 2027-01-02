// Copyright Justin Bishop, 2026

import GRDB

extension Schema {
  static func migrateV92(_ db: Database) throws {
    try db.create(table: "newEpisodeAutomationJob") { table in
      table.primaryKey {
        table.column("episodeId", .integer).references("episode", onDelete: .cascade)
        table.column("kind", .text)
          .check { ["transcription", "cache", "notification"].contains($0) }
      }
    }
  }
}
