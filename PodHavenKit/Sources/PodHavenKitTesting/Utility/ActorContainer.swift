// Copyright Justin Bishop, 2025

public actor ActorContainer<T: Sendable & Equatable> {
  private var item: T?

  public init(item: T? = nil) {
    self.item = item
  }

  public func set(_ item: T) { self.item = item }
  public func get() -> T? { item }
  public func reset() { item = nil }
  public func hasItem() -> Bool { item != nil }
  public func isEqual(to other: T) -> Bool { item == other }

  public func waitForItem() async throws {
    try await Wait.until(
      { await self.hasItem() },
      { "Expected to have an item" }
    )
  }

  public func waitForEqual(to expected: T) async throws {
    try await Wait.until(
      { await self.isEqual(to: expected) },
      { "Expected item to equal \(expected), but got \(String(describing: await self.get()))" }
    )
  }
}

// MARK: - Collection Extensions

extension ActorContainer where T: Collection {
  public func count() -> Int {
    item?.count ?? 0
  }

  public func waitForCount(_ expectedCount: Int) async throws {
    try await Wait.until(
      { await self.count() >= expectedCount },
      { "Expected count \(expectedCount), but got \(await self.count())" }
    )
  }
}

// MARK: - RangeReplaceableCollection Extensions

extension ActorContainer where T: RangeReplaceableCollection {
  public func append(_ element: T.Element) {
    var collection = item ?? T()
    collection.append(element)
    item = collection
  }
}
