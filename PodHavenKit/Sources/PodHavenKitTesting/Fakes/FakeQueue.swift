// Copyright Justin Bishop, 2025

public import FactoryKit
public import GRDB
public import PodHavenData
public import PodHavenKit
public import Tagged

extension Container {
  public var fakeQueue: Factory<FakeQueue> {
    Factory(self) { FakeQueue(self.makeQueue()) }.scope(.cached)
  }
}

// TODO: Make this a struct to avoid Task {
public struct FakeQueue: Sendable, FakeCallable, Queueing {
  public typealias BeforeDequeueEpisode = @Sendable (Episode.ID) async throws -> Void
  public typealias BeforeEnforceMaxQueueLength = @Sendable () async throws -> Void
  public typealias BeforeNextEpisode = @Sendable () async throws -> Void
  public typealias BeforeUnshiftEpisode = @Sendable (Episode.ID) async throws -> Void

  public let callOrder = ThreadSafe<Int>(0)
  public let callsByType = ThreadSafe<[ObjectIdentifier: [any MethodCalling]]>([:])
  private let beforeDequeueEpisodeHandler = ThreadSafe<BeforeDequeueEpisode?>(nil)
  private let beforeEnforceMaxQueueLengthHandler = ThreadSafe<BeforeEnforceMaxQueueLength?>(nil)
  private let beforeNextEpisodeHandler = ThreadSafe<BeforeNextEpisode?>(nil)
  private let beforeUnshiftEpisodeHandler = ThreadSafe<BeforeUnshiftEpisode?>(nil)

  private let queue: any Queueing

  init(_ queue: any Queueing) {
    self.queue = queue
  }

  // MARK: - Queueing

  public var nextEpisode: PodcastEpisode? {
    get async throws {
      recordCall(methodName: "nextEpisode", parameters: ())
      let beforeNextEpisode = beforeNextEpisodeHandler { handler in
        let current = handler
        handler = nil
        return current
      }
      if let beforeNextEpisode {
        try await beforeNextEpisode()
      }
      return try await queue.nextEpisode
    }
  }

  public func clear() async throws {
    recordCall(methodName: "clear", parameters: ())
    try await queue.clear()
  }

  public func replace(_ episodeIDs: [Episode.ID]) async throws {
    recordCall(methodName: "replace", parameters: episodeIDs)
    try await queue.replace(episodeIDs)
  }

  public func dequeue(_ db: Database, _ episodeIDs: [Episode.ID]) throws {
    recordCall(methodName: "dequeue", parameters: episodeIDs)
    try queue.dequeue(db, episodeIDs)
  }

  public func dequeue(_ episodeIDs: [Episode.ID]) async throws {
    recordCall(methodName: "dequeue", parameters: episodeIDs)
    try await queue.dequeue(episodeIDs)
  }

  public func dequeue(_ episodeID: Episode.ID) async throws {
    recordCall(methodName: "dequeue", parameters: episodeID)
    let beforeDequeueEpisode = beforeDequeueEpisodeHandler { handler in
      let current = handler
      handler = nil
      return current
    }
    if let beforeDequeueEpisode {
      try await beforeDequeueEpisode(episodeID)
    }
    try await queue.dequeue(episodeID)
  }

  public func insert(_ episodeID: Episode.ID, at newPosition: Int) async throws {
    recordCall(
      methodName: "insert",
      parameters: (episodeID: episodeID, newPosition: newPosition)
    )
    try await queue.insert(episodeID, at: newPosition)
  }

  public func unshift(_ db: Database, _ episodeIDs: [Episode.ID]) throws {
    recordCall(methodName: "unshift", parameters: episodeIDs)
    try queue.unshift(db, episodeIDs)
  }

  public func unshift(_ episodeIDs: [Episode.ID]) async throws {
    recordCall(methodName: "unshift", parameters: episodeIDs)
    try await queue.unshift(episodeIDs)
  }

  public func unshift(_ episodeID: Episode.ID) async throws {
    recordCall(methodName: "unshift", parameters: episodeID)
    if let beforeUnshiftEpisode = beforeUnshiftEpisodeHandler() {
      try await beforeUnshiftEpisode(episodeID)
    }
    try await queue.unshift(episodeID)
  }

  public func unshift(_ episodeID: Episode.ID, if shouldQueue: @Sendable () -> Bool) async throws
    -> Bool
  {
    recordCall(methodName: "unshift", parameters: episodeID)
    if let beforeUnshiftEpisode = beforeUnshiftEpisodeHandler() {
      try await beforeUnshiftEpisode(episodeID)
    }
    return try await queue.unshift(episodeID, if: shouldQueue)
  }

  public func append(_ db: Database, _ episodeIDs: [Episode.ID]) throws {
    recordCall(methodName: "append", parameters: episodeIDs)
    try queue.append(db, episodeIDs)
  }

  public func append(_ episodeIDs: [Episode.ID]) async throws {
    recordCall(methodName: "append", parameters: episodeIDs)
    try await queue.append(episodeIDs)
  }

  public func append(_ episodeID: Episode.ID) async throws {
    recordCall(methodName: "append", parameters: episodeID)
    try await queue.append(episodeID)
  }

  public func updateQueueOrders(_ episodeIDs: [Episode.ID]) async throws {
    recordCall(methodName: "updateQueueOrders", parameters: episodeIDs)
    try await queue.updateQueueOrders(episodeIDs)
  }

  public func enforceMaxQueueLength() async throws {
    recordCall(methodName: "enforceMaxQueueLength", parameters: ())
    let beforeEnforceMaxQueueLength = beforeEnforceMaxQueueLengthHandler { handler in
      let current = handler
      handler = nil
      return current
    }
    if let beforeEnforceMaxQueueLength {
      try await beforeEnforceMaxQueueLength()
    }
    try await queue.enforceMaxQueueLength()
  }

  public func limitPodcast(
    _ db: Database,
    podcastID: Podcast.ID,
    incoming: [Episode],
    to limit: Int
  ) throws -> [Episode] {
    recordCall(
      methodName: "limitPodcast",
      parameters: (podcastID: podcastID, incoming: incoming, limit: limit)
    )
    return try queue.limitPodcast(db, podcastID: podcastID, incoming: incoming, to: limit)
  }

  // MARK: - Test Control

  public func beforeNextDequeueEpisode(_ handler: @escaping BeforeDequeueEpisode) {
    beforeDequeueEpisodeHandler(handler)
  }

  public func beforeNextEnforceMaxQueueLength(_ handler: @escaping BeforeEnforceMaxQueueLength) {
    beforeEnforceMaxQueueLengthHandler(handler)
  }

  public func beforeNextEpisode(_ handler: @escaping BeforeNextEpisode) {
    beforeNextEpisodeHandler(handler)
  }

  public func beforeUnshiftEpisode(_ handler: @escaping BeforeUnshiftEpisode) {
    beforeUnshiftEpisodeHandler(handler)
  }
}
