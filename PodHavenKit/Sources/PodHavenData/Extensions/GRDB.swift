// Copyright Justin Bishop, 2025

import Foundation
public import GRDB
public import IdentifiedCollections

extension TableRecord where Self: Identifiable {
  public static func withID(_ id: ID) -> QueryInterfaceRequest<Self>
  where Self.ID: DatabaseValueConvertible {
    filter(id: id)
  }

  public static func withIDs(_ ids: any Collection<ID>) -> QueryInterfaceRequest<Self>
  where Self.ID: DatabaseValueConvertible {
    filter(ids.contains(Schema.id))
  }
}

extension FetchRequest where RowDecoder: FetchableRecord & Identifiable {
  // Returns an identified array of fetched records.
  public func fetchIdentifiedArray(_ db: Database) throws -> IdentifiedArrayOf<RowDecoder> {
    try IdentifiedArray(fetchCursor(db))
  }

  // Returns an identified array keyed by a custom property instead of `id`.
  public func fetchIdentifiedArray<Key: Hashable>(
    _ db: Database,
    id: KeyPath<RowDecoder, Key>
  ) throws -> IdentifiedArray<Key, RowDecoder> {
    try IdentifiedArray(uniqueElements: fetchAll(db), id: id)
  }
}

// SQLite's two-argument scalar MAX. GRDB's top-level `max` is the aggregate
// form, so this fills the gap for `UPDATE … SET col = MAX(col, :value)`.
public func sqlMax(_ a: any SQLSpecificExpressible, _ b: any SQLExpressible) -> SQLExpression {
  SQL("MAX(\(a), \(b))").sqlExpression
}
