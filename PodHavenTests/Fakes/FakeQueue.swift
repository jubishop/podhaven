// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Tagged

@testable import PodHaven

extension Container {
  var fakeQueue: Factory<FakeQueue> {
    Factory(self) { FakeQueue(self.makeQueue()) }.scope(.cached)
  }
}

// TODO: Make this a struct to avoid Task {
struct FakeQueue: Sendable, FakeCallable, Queueing {
  typealias BeforeDequeueEpisode = @Sendable (Episode.ID) async throws -> Void
  typealias BeforeEnforceMaxQueueLength = @Sendable () async throws -> Void
  typealias BeforeNextEpisode = @Sendable () async throws -> Void
  typealias BeforeUnshiftEpisode = @Sendable (Episode.ID) async throws -> Void

  let callOrder = ThreadSafe<Int>(0)
  let callsByType = ThreadSafe<[ObjectIdentifier: [any MethodCalling]]>([:])
  private let beforeDequeueEpisodeHandler = ThreadSafe<BeforeDequeueEpisode?>(nil)
  private let beforeEnforceMaxQueueLengthHandler = ThreadSafe<BeforeEnforceMaxQueueLength?>(nil)
  private let beforeNextEpisodeHandler = ThreadSafe<BeforeNextEpisode?>(nil)
  private let beforeUnshiftEpisodeHandler = ThreadSafe<BeforeUnshiftEpisode?>(nil)

  private let queue: any Queueing

  init(_ queue: any Queueing) {
    self.queue = queue
  }

  // MARK: - Queueing

  var nextEpisode: PodcastEpisode? {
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

  func clear() async throws {
    recordCall(methodName: "clear", parameters: ())
    try await queue.clear()
  }

  func replace(_ episodeIDs: [Episode.ID]) async throws {
    recordCall(methodName: "replace", parameters: episodeIDs)
    try await queue.replace(episodeIDs)
  }

  func dequeue(_ db: Database, _ episodeIDs: [Episode.ID]) throws {
    recordCall(methodName: "dequeue", parameters: episodeIDs)
    try queue.dequeue(db, episodeIDs)
  }

  func dequeue(_ episodeIDs: [Episode.ID]) async throws {
    recordCall(methodName: "dequeue", parameters: episodeIDs)
    try await queue.dequeue(episodeIDs)
  }

  func dequeue(_ episodeID: Episode.ID) async throws {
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

  func insert(_ episodeID: Episode.ID, at newPosition: Int) async throws {
    recordCall(
      methodName: "insert",
      parameters: (episodeID: episodeID, newPosition: newPosition)
    )
    try await queue.insert(episodeID, at: newPosition)
  }

  func unshift(_ db: Database, _ episodeIDs: [Episode.ID]) throws {
    recordCall(methodName: "unshift", parameters: episodeIDs)
    try queue.unshift(db, episodeIDs)
  }

  func unshift(_ episodeIDs: [Episode.ID]) async throws {
    recordCall(methodName: "unshift", parameters: episodeIDs)
    try await queue.unshift(episodeIDs)
  }

  func unshift(_ episodeID: Episode.ID) async throws {
    recordCall(methodName: "unshift", parameters: episodeID)
    if let beforeUnshiftEpisode = beforeUnshiftEpisodeHandler() {
      try await beforeUnshiftEpisode(episodeID)
    }
    try await queue.unshift(episodeID)
  }

  func unshift(_ episodeID: Episode.ID, if shouldQueue: @Sendable () -> Bool) async throws -> Bool {
    recordCall(methodName: "unshift", parameters: episodeID)
    if let beforeUnshiftEpisode = beforeUnshiftEpisodeHandler() {
      try await beforeUnshiftEpisode(episodeID)
    }
    return try await queue.unshift(episodeID, if: shouldQueue)
  }

  func append(_ db: Database, _ episodeIDs: [Episode.ID]) throws {
    recordCall(methodName: "append", parameters: episodeIDs)
    try queue.append(db, episodeIDs)
  }

  func append(_ episodeIDs: [Episode.ID]) async throws {
    recordCall(methodName: "append", parameters: episodeIDs)
    try await queue.append(episodeIDs)
  }

  func append(_ episodeID: Episode.ID) async throws {
    recordCall(methodName: "append", parameters: episodeID)
    try await queue.append(episodeID)
  }

  func updateQueueOrders(_ episodeIDs: [Episode.ID]) async throws {
    recordCall(methodName: "updateQueueOrders", parameters: episodeIDs)
    try await queue.updateQueueOrders(episodeIDs)
  }

  func enforceMaxQueueLength() async throws {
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

  func limitPodcast(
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

  func beforeNextDequeueEpisode(_ handler: @escaping BeforeDequeueEpisode) {
    beforeDequeueEpisodeHandler(handler)
  }

  func beforeNextEnforceMaxQueueLength(_ handler: @escaping BeforeEnforceMaxQueueLength) {
    beforeEnforceMaxQueueLengthHandler(handler)
  }

  func beforeNextEpisode(_ handler: @escaping BeforeNextEpisode) {
    beforeNextEpisodeHandler(handler)
  }

  func beforeUnshiftEpisode(_ handler: @escaping BeforeUnshiftEpisode) {
    beforeUnshiftEpisodeHandler(handler)
  }
}
