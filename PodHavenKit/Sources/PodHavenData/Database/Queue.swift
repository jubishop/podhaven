// Copyright Justin Bishop, 2025

import AVFoundation
public import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import Logging
import PodHavenKit
import Tagged

extension Container {
  // The app's settings show this one too.
  public var maxQueueLength: Factory<Broadcast<Int>> {
    Factory(self) { PersistedBroadcast(wrappedValue: 50, "maxQueueLength").projectedValue }
      .scope(.cached)
  }

  public var queue: Factory<any Queueing> {
    Factory(self) { self.makeQueue() }.scope(.cached)
  }
}

struct Queue: Queueing {
  private static let log = Log.as(LogSubsystem.Database.queue)

  // MARK: - Initialization

  private let reader: AppDB.Reader
  private let writer: AppDB.Writer
  init(reader: AppDB.Reader, writer: AppDB.Writer) {
    self.reader = reader
    self.writer = writer
  }

  // MARK: - Public Functions / Getters

  var nextEpisode: PodcastEpisode? {
    get async throws {
      try await reader.read { db in
        try Episode
          .filter { $0.queueOrder == 0 }
          .including(required: Episode.podcast)
          .asRequest(of: PodcastEpisode.self)
          .fetchOne(db)
      }
    }
  }

  func clear() async throws {
    try await writer.write { db in
      try _clear(db)
    }
  }

  func replace(_ episodeIDs: [Episode.ID]) async throws {
    try await writer.write { db in
      let requestedCount = episodeIDs.count
      let episodeIDs = try _uniqueExistingEpisodeIDs(db, from: episodeIDs)
      let droppedCount = requestedCount - episodeIDs.count
      if droppedCount > 0 {
        Self.log.debug("queue: replace dropped \(droppedCount) duplicate or missing episode IDs")
      }

      try _clear(db)

      // _clear nulled queueOrder for every row, so every id here looks newly queued.
      try _updateQueueDate(db, episodeIDs)

      for (index, episodeID) in episodeIDs.enumerated() {
        try _setToPosition(db, episodeID: episodeID, position: index)
      }
    }
  }

  func dequeue(_ db: Database, _ episodeIDs: [Episode.ID]) throws {
    try _dequeue(db, episodeIDs)
  }

  func dequeue(_ episodeIDs: [Episode.ID]) async throws {
    try await writer.write { db in
      try dequeue(db, episodeIDs)
    }
  }

  func dequeue(_ episodeID: Episode.ID) async throws {
    try await dequeue([episodeID])
  }

  func insert(_ episodeID: Episode.ID, at newPosition: Int) async throws {
    Self.log.debug("queue: inserting \(episodeID) at position \(newPosition)")

    try await writer.write { db in
      let existingEpisodeIDs = try _uniqueExistingEpisodeIDs(db, from: [episodeID])
      guard !existingEpisodeIDs.isEmpty else {
        Self.log.debug("queue: insert dropped missing episode \(episodeID)")
        return
      }

      // IMPORTANT: Update queueDate BEFORE inserting.
      try _updateQueueDate(db, [episodeID])

      try _insert(db, episodeID, at: newPosition)
    }
  }

  func unshift(_ db: Database, _ episodeIDs: [Episode.ID]) throws {
    try _unshift(db, episodeIDs)
  }

  func unshift(_ episodeIDs: [Episode.ID]) async throws {
    try await writer.write { db in
      try unshift(db, episodeIDs)
    }
  }

  func unshift(_ episodeID: Episode.ID) async throws {
    try await unshift([episodeID])
  }

  func unshift(_ episodeID: Episode.ID, if shouldQueue: @Sendable () -> Bool) async throws -> Bool {
    try await writer.write { db in
      guard shouldQueue(), try Episode.withID(episodeID).fetchCount(db) > 0 else { return false }
      try unshift(db, [episodeID])
      return true
    }
  }

  func append(_ db: Database, _ episodeIDs: [Episode.ID]) throws {
    try _append(db, episodeIDs)
  }

  func append(_ episodeIDs: [Episode.ID]) async throws {
    try await writer.write { db in
      try append(db, episodeIDs)
    }
  }

  func append(_ episodeID: Episode.ID) async throws {
    try await append([episodeID])
  }

  func updateQueueOrders(_ episodeIDs: [Episode.ID]) async throws {
    Self.log.debug("queue: updating queue orders for \(episodeIDs.count) episodes")

    guard episodeIDs.count > 1 else { return }

    try await writer.write { db in
      let queuedIDs = Set(
        try Episode
          .all()
          .queued()
          .select(Episode.Columns.id, as: Episode.ID.self)
          .fetchAll(db)
      )

      // The order is computed from a snapshot taken before the (possibly slow,
      // async) sort. If the live queue changed underneath us — e.g. a dequeue
      // from playback completion landing during a recommendation-score sort —
      // skip rather than corrupting queueOrder or crashing the dense-sequence
      // invariant.
      guard Set(episodeIDs) == queuedIDs else {
        Self.log.notice(
          """
          queue: skipping reorder — the \(episodeIDs.count) supplied ids no longer \
          match the \(queuedIDs.count) queued episodes
          """
        )
        return
      }

      for (index, episodeID) in episodeIDs.enumerated() {
        try Episode
          .withID(episodeID)
          .updateAll(db, Episode.Columns.queueOrder.set(to: index))
      }
    }
  }

  func enforceMaxQueueLength() async throws {
    try await writer.write { db in
      try _enforceMaxQueueLength(db)
    }
  }

  // Keeps only the `limit` newest episodes (by pubDate) among the podcast's
  // currently-queued and incoming episodes, evicting the podcast's own oldest
  // queued episodes to make room. Returns the incoming episodes that fit, in
  // their original order, for the caller to queue.
  func limitPodcast(
    _ db: Database,
    podcastID: Podcast.ID,
    incoming: [Episode],
    to limit: Int
  ) throws -> [Episode] {
    Assert.precondition(db.isInsideTransaction, "limitPodcast method requires a transaction")

    let existingQueued =
      try Episode
      .all()
      .queued()
      .filter(Episode.Columns.podcastId == podcastID)
      .order(\.pubDate.desc)
      .fetchAll(db)

    let survivingIDs = Set(
      (existingQueued + incoming)
        .sorted { $0.pubDate > $1.pubDate }
        .prefix(limit)
        .map(\.id)
    )

    // Only trim when at least one incoming episode is actually being auto-queued.
    // When the incoming episodes are all older than the limit window, none survive
    // and the existing queue is left untouched.
    let survivors = incoming.filter { survivingIDs.contains($0.id) }
    guard !survivors.isEmpty else { return [] }

    let staleIDs = existingQueued.filter { !survivingIDs.contains($0.id) }.map(\.id)
    if !staleIDs.isEmpty {
      try _dequeue(db, staleIDs)
    }

    return survivors
  }

  // MARK: - Private Helpers

  private func _uniqueExistingEpisodeIDs(
    _ db: Database,
    from episodeIDs: [Episode.ID]
  ) throws -> [Episode.ID] {
    Assert.precondition(db.isInsideTransaction, "uniqueExistingEpisodeIDs requires a transaction")

    let existingEpisodeIDs = Set(
      try Episode
        .withIDs(episodeIDs)
        .select(Episode.Columns.id, as: Episode.ID.self)
        .fetchAll(db)
    )
    var seenEpisodeIDs = Set<Episode.ID>()
    return episodeIDs.filter { episodeID in
      guard seenEpisodeIDs.insert(episodeID).inserted else { return false }
      return existingEpisodeIDs.contains(episodeID)
    }
  }

  private func _updateQueueDate(_ db: Database, _ episodeIDs: [Episode.ID]) throws {
    Assert.precondition(db.isInsideTransaction, "updateQueueDate method requires a transaction")

    guard !episodeIDs.isEmpty
    else { return }

    // Only update queueDate for episodes that are not currently queued.
    try Episode
      .withIDs(episodeIDs)
      .unqueued()
      .updateAll(db, Episode.Columns.queueDate.set(to: Date()))
  }

  private func _dequeue(_ db: Database, _ episodeIDs: [Episode.ID]) throws {
    Assert.precondition(db.isInsideTransaction, "dequeue method requires a transaction")

    guard !episodeIDs.isEmpty
    else {
      Self.log.debug("Calling dequeue with empty episodeIDs?")
      return
    }

    Self.log.debug("queue: dequeueing \(episodeIDs)")

    try Episode
      .withIDs(episodeIDs)
      .updateAll(db, Episode.Columns.queueOrder.set(to: nil))

    // Renumber remaining episodes so queueOrder stays a dense 0-based sequence.
    try db.execute(
      sql: """
          WITH numbered_rows AS (
            SELECT 
              ROW_NUMBER() OVER (ORDER BY queueOrder) - 1 AS new_position,
              id AS episode_id
            FROM episode
            WHERE queueOrder IS NOT NULL
          )
          UPDATE episode
          SET queueOrder = (
            SELECT new_position
            FROM numbered_rows
            WHERE numbered_rows.episode_id = episode.id
          )
          WHERE id IN (
            SELECT episode_id FROM numbered_rows
          )
        """
    )
  }

  private func _fetchOldPosition(_ db: Database, for episodeID: Episode.ID) throws -> Int? {
    Assert.precondition(db.isInsideTransaction, "fetchOldPosition method requires a transaction")

    return try Episode.withID(episodeID).select(Episode.Columns.queueOrder).fetchOne(db)
  }

  private func _insert(
    _ db: Database,
    _ episodeID: Episode.ID,
    at newPosition: Int
  ) throws {
    Assert.precondition(db.isInsideTransaction, "insert method requires a transaction")

    let oldPosition = try _fetchOldPosition(db, for: episodeID) ?? Int.max
    let computedNewPosition = newPosition > oldPosition ? newPosition - 1 : newPosition
    try _move(db, episodeID, from: oldPosition, to: computedNewPosition)
    try _setToPosition(db, episodeID: episodeID, position: computedNewPosition)
  }

  private func _unshift(_ db: Database, _ episodeIDs: [Episode.ID]) throws {
    Assert.precondition(db.isInsideTransaction, "unshift method requires a transaction")

    guard !episodeIDs.isEmpty
    else {
      Self.log.debug("Calling unshift with empty episodeIDs?")
      return
    }

    let requestedCount = episodeIDs.count
    // Episodes past the max queue length would be trimmed right after queueing.
    let episodeIDs = Array(
      try _uniqueExistingEpisodeIDs(db, from: episodeIDs)
        .prefix(Container.shared.maxQueueLength().value)
    )
    let droppedCount = requestedCount - episodeIDs.count
    if droppedCount > 0 {
      Self.log.debug(
        "queue: unshift dropped \(droppedCount) duplicate, missing, or over-limit episode IDs"
      )
    }
    guard !episodeIDs.isEmpty else { return }

    Self.log.debug("queue: unshifting \(episodeIDs)")

    // Must update queueDate BEFORE dequeueing — _dequeue clears the rows we'd otherwise key on.
    try _updateQueueDate(db, episodeIDs)
    try _dequeue(db, episodeIDs)

    try Episode
      .all()
      .queued()
      .updateAll(
        db,
        Episode.Columns.queueOrder.set(to: Episode.Columns.queueOrder + episodeIDs.count)
      )

    for (index, id) in episodeIDs.enumerated() {
      try Episode
        .withID(id)
        .updateAll(db, Episode.Columns.queueOrder.set(to: index))
    }

    try _enforceMaxQueueLength(db)
  }

  private func _append(_ db: Database, _ episodeIDs: [Episode.ID]) throws {
    Assert.precondition(db.isInsideTransaction, "append method requires a transaction")

    guard !episodeIDs.isEmpty
    else {
      Self.log.warning("Calling append with empty episodeIDs?")
      return
    }

    let requestedCount = episodeIDs.count
    let episodeIDs = try _uniqueExistingEpisodeIDs(db, from: episodeIDs)
    let droppedCount = requestedCount - episodeIDs.count
    if droppedCount > 0 {
      Self.log.debug("queue: append dropped \(droppedCount) duplicate or missing episode IDs")
    }
    guard !episodeIDs.isEmpty else { return }

    Self.log.debug("queue: appending \(episodeIDs)")

    let maxQueueLength = Container.shared.maxQueueLength().value
    let queuedIDs = Set(
      try Episode
        .all()
        .queued()
        .select(Episode.Columns.id, as: Episode.ID.self)
        .fetchAll(db)
    )
    // Already-queued episodes only move, so new episodes get the room left after them.
    let availableSpace = max(maxQueueLength - queuedIDs.count, 0)
    let newIDsToAppend = Set(
      episodeIDs.filter { !queuedIDs.contains($0) }.prefix(availableSpace)
    )
    let episodesToAppend = episodeIDs.filter {
      queuedIDs.contains($0) || newIDsToAppend.contains($0)
    }

    guard !episodesToAppend.isEmpty else {
      Self.log.debug(
        """
        cannot append \(episodeIDs.count) episodes, \
        queue is at max length of \(maxQueueLength)
        """
      )
      return
    }

    if episodesToAppend.count < episodeIDs.count {
      let skippedCount = episodeIDs.count - episodesToAppend.count
      Self.log.debug(
        """
        appending \(episodesToAppend.count) episodes, \
        skipping \(skippedCount) due to max queue length of \(maxQueueLength)
        """
      )
    }

    // Must update queueDate BEFORE dequeueing — _dequeue clears the rows we'd otherwise key on.
    try _updateQueueDate(db, episodesToAppend)
    try _dequeue(db, episodesToAppend)

    let maxPosition =
      try Episode
      .select(max(Episode.Columns.queueOrder), as: Int.self)
      .fetchOne(db) ?? -1

    for (index, id) in episodesToAppend.enumerated() {
      try Episode
        .withID(id)
        .updateAll(db, Episode.Columns.queueOrder.set(to: index + maxPosition + 1))
    }
  }

  private func _move(
    _ db: Database,
    _ episodeID: Episode.ID,
    from oldPosition: Int,
    to newPosition: Int
  ) throws {
    guard newPosition != oldPosition else { return }
    Assert.precondition(db.isInsideTransaction, "move method requires a transaction")

    Self.log.debug(
      "queue: moving episode \(episodeID) from position \(oldPosition) to \(newPosition)"
    )

    if newPosition > oldPosition {
      try Episode.filter {
        $0.queueOrder > oldPosition && $0.queueOrder <= newPosition
      }
      .updateAll(db, Episode.Columns.queueOrder.set(to: Episode.Columns.queueOrder - 1))
    } else {
      try Episode.filter {
        $0.queueOrder >= newPosition && $0.queueOrder < oldPosition
      }
      .updateAll(db, Episode.Columns.queueOrder.set(to: Episode.Columns.queueOrder + 1))
    }
  }

  private func _setToPosition(_ db: Database, episodeID: Episode.ID, position: Int) throws {
    Assert.precondition(db.isInsideTransaction, "setToPosition method requires a transaction")

    try Episode.withID(episodeID).updateAll(db, Episode.Columns.queueOrder.set(to: position))
  }

  private func _enforceMaxQueueLength(_ db: Database) throws {
    Assert.precondition(
      db.isInsideTransaction,
      "enforceMaxQueueLength method requires a transaction"
    )

    let maxQueueLength = Container.shared.maxQueueLength().value

    let currentCount =
      try Episode
      .all()
      .queued()
      .fetchCount(db)

    let episodesToRemove = currentCount - maxQueueLength
    guard episodesToRemove > 0 else { return }

    Self.log.debug(
      """
      enforcing max queue length of \(maxQueueLength), \
      removing \(episodesToRemove) episodes from end
      """
    )

    let episodeIDsToRemove =
      try Episode
      .all()
      .queued()
      .order(\.queueOrder.desc)
      .limit(episodesToRemove)
      .fetchAll(db)
      .map(\.id)

    try _dequeue(db, episodeIDsToRemove)
  }

  private func _clear(_ db: Database) throws {
    Assert.precondition(db.isInsideTransaction, "clear method requires a transaction")

    try Episode.all().queued().updateAll(db, Episode.Columns.queueOrder.set(to: nil))
  }
}
