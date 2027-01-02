// Copyright Justin Bishop, 2027

public import GRDB

// Read-only access to the library's database, for a read that a protocol here has no method for.
public protocol DatabaseReading: Sendable {
  @discardableResult
  func read<Value: Sendable>(
    _ value: @Sendable (Database) throws -> Value
  ) async throws -> Value
}
