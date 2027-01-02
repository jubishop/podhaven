// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import PodHavenData
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("Embedding repo tests", .container)
class EmbeddingRepoTests {
  @DynamicInjected(\.appDB) private var appDB
  @DynamicInjected(\.recommendationRepo) private var recommendationRepo
  @DynamicInjected(\.repo) private var repo

  // MARK: - Helpers

  private func createPodcastEpisode(
    title: String = String.random(),
    description: String? = nil,
    podcastDescription: String = String.random(),
    rating: EpisodeRating? = nil,
    pubDate: Date? = Date(),
    finishDate: Date? = nil,
    currentTime: CMTime? = nil,
    queueOrder: Int? = nil
  ) async throws -> PodcastEpisode {
    let podcastEpisodes = try await repo.upsertPodcastEpisodes([
      UnsavedPodcastEpisode(
        unsavedPodcast: try Create.unsavedPodcast(description: podcastDescription),
        unsavedEpisode: try Create.unsavedEpisode(
          title: title,
          pubDate: pubDate,
          description: description,
          finishDate: finishDate,
          currentTime: currentTime,
          queueOrder: queueOrder,
          rating: rating
        )
      )
    ])
    return try #require(podcastEpisodes.first)
  }

  private func insertEmbedding(
    for episodeID: Episode.ID,
    revision: Int = 1,
    backdated: Bool = false
  ) async throws {
    let unsaved = UnsavedEpisodeEmbedding(
      episodeId: episodeID,
      vector: UnsavedEpisodeEmbedding.vectorData(from: [1.0, 0.0, 0.0]),
      sourceHash: "test-hash",
      embeddingRevision: revision,
      recipeVersion: EmbeddingService.recipeVersion,
      dimension: 3,
      verificationDate: Date()
    )
    try await recommendationRepo.upsertEmbeddings([unsaved])

    if backdated {
      // Push verificationDate into the past so trigger-updated contentUpdatedAt is clearly newer
      try await appDB.unsafeTestDB.write { db in
        try db.execute(
          sql: """
            UPDATE episodeEmbedding SET verificationDate = datetime('now', '-1 hour')
            WHERE episodeId = ?
            """,
          arguments: [episodeID]
        )
      }
    }
  }

  private func contentUpdatedAt(forEpisode episodeID: Episode.ID) async throws -> String? {
    try await appDB.unsafeTestDB.read { db in
      try String.fetchOne(
        db,
        sql: "SELECT contentUpdatedAt FROM episode WHERE id = ?",
        arguments: [episodeID]
      )
    }
  }

  private func contentUpdatedAt(forPodcast podcastID: Podcast.ID) async throws -> String? {
    try await appDB.unsafeTestDB.read { db in
      try String.fetchOne(
        db,
        sql: "SELECT contentUpdatedAt FROM podcast WHERE id = ?",
        arguments: [podcastID]
      )
    }
  }

  // MARK: - Trigger Behavior Tests

  @Test("episode trigger updates contentUpdatedAt when title changes")
  func episodeTitleTrigger() async throws {
    let pe = try await createPodcastEpisode(title: "Original Title")
    let before = try #require(try await contentUpdatedAt(forEpisode: pe.episode.id))

    _ = try await repo.upsertPodcastEpisodes([
      UnsavedPodcastEpisode(
        unsavedPodcast: try pe.podcast.toOriginalUnsavedPodcast(),
        unsavedEpisode: try Create.unsavedEpisode(
          guid: pe.episode.unsaved.guid,
          mediaURL: pe.episode.unsaved.mediaURL,
          title: "Changed Title"
        )
      )
    ])

    let after = try #require(try await contentUpdatedAt(forEpisode: pe.episode.id))
    #expect(after >= before)
  }

  @Test("episode trigger updates contentUpdatedAt when description changes")
  func episodeDescriptionTrigger() async throws {
    let pe = try await createPodcastEpisode(
      title: "Trigger Test",
      description: "Original description"
    )
    let before = try #require(try await contentUpdatedAt(forEpisode: pe.episode.id))

    _ = try await repo.upsertPodcastEpisodes([
      UnsavedPodcastEpisode(
        unsavedPodcast: try pe.podcast.toOriginalUnsavedPodcast(),
        unsavedEpisode: try Create.unsavedEpisode(
          guid: pe.episode.unsaved.guid,
          mediaURL: pe.episode.unsaved.mediaURL,
          title: "Trigger Test",
          description: "Changed description"
        )
      )
    ])

    let after = try #require(try await contentUpdatedAt(forEpisode: pe.episode.id))
    #expect(after >= before)
  }

  @Test("episode trigger does not fire when non-content fields change")
  func episodeTriggerIgnoresNonContent() async throws {
    let pe = try await createPodcastEpisode(title: "Same Title", description: "Same Description")
    let before = try await contentUpdatedAt(forEpisode: pe.episode.id)

    // Re-upsert same title/description — trigger should not fire
    _ = try await repo.upsertPodcastEpisodes([
      UnsavedPodcastEpisode(
        unsavedPodcast: try pe.podcast.toOriginalUnsavedPodcast(),
        unsavedEpisode: try Create.unsavedEpisode(
          guid: pe.episode.unsaved.guid,
          mediaURL: pe.episode.unsaved.mediaURL,
          title: "Same Title",
          description: "Same Description"
        )
      )
    ])

    let after = try await contentUpdatedAt(forEpisode: pe.episode.id)
    #expect(after == before)
  }

  @Test("podcast trigger updates contentUpdatedAt when description changes")
  func podcastDescriptionTrigger() async throws {
    let pe = try await createPodcastEpisode(podcastDescription: "Original podcast desc")
    let before = try #require(try await contentUpdatedAt(forPodcast: pe.podcast.id))

    _ = try await repo.upsertPodcastEpisodes([
      UnsavedPodcastEpisode(
        unsavedPodcast: try Create.unsavedPodcast(
          feedURL: pe.podcast.feedURL,
          title: pe.podcast.title,
          image: pe.podcast.image,
          description: "Changed podcast desc",
          link: pe.podcast.link
        ),
        unsavedEpisode: try pe.episode.toOriginalUnsavedEpisode()
      )
    ])

    let after = try #require(try await contentUpdatedAt(forPodcast: pe.podcast.id))
    #expect(after >= before)
  }

  @Test("podcast trigger does not fire when description is unchanged")
  func podcastTriggerIgnoresUnchanged() async throws {
    let pe = try await createPodcastEpisode(podcastDescription: "Stable desc")
    let before = try await contentUpdatedAt(forPodcast: pe.podcast.id)

    _ = try await repo.upsertPodcastEpisodes([
      UnsavedPodcastEpisode(
        unsavedPodcast: try Create.unsavedPodcast(
          feedURL: pe.podcast.feedURL,
          title: pe.podcast.title,
          image: pe.podcast.image,
          description: "Stable desc",
          link: pe.podcast.link
        ),
        unsavedEpisode: try pe.episode.toOriginalUnsavedEpisode()
      )
    ])

    let after = try await contentUpdatedAt(forPodcast: pe.podcast.id)
    #expect(after == before)
  }

  // MARK: - episodesNeedingEmbeddings Tests

  @Test("includes rated episodes without embeddings")
  func ratedEpisodesIncluded() async throws {
    let pe = try await createPodcastEpisode(rating: .loved)

    let result = try await recommendationRepo.episodesNeedingEmbeddings(revision: 1)
    #expect(result.contains(pe.episode.id))
  }

  @Test("limits pending embedding episodes after ordering")
  func pendingEmbeddingEpisodesLimit() async throws {
    _ = try await createPodcastEpisode()
    _ = try await createPodcastEpisode()
    _ = try await createPodcastEpisode()

    let all = try await recommendationRepo.episodesNeedingEmbeddings(revision: 1)
    let limited = try await recommendationRepo.episodesNeedingEmbeddings(
      revision: 1,
      limit: 2
    )

    #expect(all.count == 3)
    #expect(limited == Array(all.prefix(2)))
  }

  @Test("includes finished episodes that have no rating and no playback bitmap")
  func finishedNoBitmapIncluded() async throws {
    let pe = try await createPodcastEpisode(finishDate: Date())

    let result = try await recommendationRepo.episodesNeedingEmbeddings(revision: 1)
    #expect(result.contains(pe.episode.id))
  }

  @Test("includes episodes with a playback bitmap even after finish")
  func playedThenFinishedIncluded() async throws {
    let pe = try await createPodcastEpisode()
    try await repo.updateDuration(pe.episode.id, duration: CMTime.seconds(300))
    try await repo.updatePlayback(
      pe.episode.id,
      currentTime: CMTime.seconds(60),
      playedFrom: CMTime.seconds(0),
      now: Date()
    )
    try await repo.markFinished(pe.episode.id)

    let result = try await recommendationRepo.episodesNeedingEmbeddings(revision: 1)
    #expect(result.contains(pe.episode.id))
  }

  @Test("includes unstarted, unfinished, unrated, unqueued episodes")
  func candidateEpisodesIncluded() async throws {
    let pe = try await createPodcastEpisode()

    let result = try await recommendationRepo.episodesNeedingEmbeddings(revision: 1)
    #expect(result.contains(pe.episode.id))
  }

  @Test("includes queued episodes")
  func queuedEpisodesIncluded() async throws {
    let pe = try await createPodcastEpisode(queueOrder: 1)

    let result = try await recommendationRepo.episodesNeedingEmbeddings(revision: 1)
    #expect(result.contains(pe.episode.id))
  }

  @Test("includes started episodes")
  func startedEpisodesIncluded() async throws {
    let pe = try await createPodcastEpisode(currentTime: CMTime(seconds: 60, preferredTimescale: 1))

    let result = try await recommendationRepo.episodesNeedingEmbeddings(revision: 1)
    #expect(result.contains(pe.episode.id))
  }

  @Test("excludes episodes with fresh embeddings at correct revision")
  func freshEmbeddingsExcluded() async throws {
    let pe = try await createPodcastEpisode(rating: .liked)
    try await insertEmbedding(for: pe.episode.id, revision: 1)

    let result = try await recommendationRepo.episodesNeedingEmbeddings(revision: 1)
    #expect(!result.contains(pe.episode.id))
  }

  @Test("pipeline refresh includes otherwise-current embeddings")
  func pipelineRefreshIncludesCurrentEmbeddings() async throws {
    let pe = try await createPodcastEpisode(rating: .liked)
    try await insertEmbedding(for: pe.episode.id, revision: 1)

    let result = try await recommendationRepo.episodesNeedingEmbeddings(
      revision: 1,
      verifiedBefore: Date.now.addingTimeInterval(60)
    )

    #expect(result.contains(pe.episode.id))
  }

  @Test("includes episodes with wrong embedding revision")
  func wrongRevisionIncluded() async throws {
    let pe = try await createPodcastEpisode(rating: .liked)
    try await insertEmbedding(for: pe.episode.id, revision: 1)

    let result = try await recommendationRepo.episodesNeedingEmbeddings(revision: 2)
    #expect(result.contains(pe.episode.id))
  }

  @Test("recipe refresh failure retries until quarantine and resets for new input")
  func recipeRefreshFailureRetriesUntilQuarantineAndResets() async throws {
    let pe = try await createPodcastEpisode(rating: .liked)
    try await insertEmbedding(for: pe.episode.id, revision: 1)
    let pipelineVersion = EmbeddingPipelineVersion(
      embeddingRevision: 1,
      recipeVersion: EmbeddingService.recipeVersion + 1
    )

    for attempt in 1...3 {
      let quarantinedCount = try await recommendationRepo.updateEmbeddingFailureState(
        failedEpisodeIDs: [pe.episode.id],
        succeededEpisodeIDs: [],
        pipelineVersion: pipelineVersion
      )
      let pending = try await recommendationRepo.episodesNeedingEmbeddings(
        pipelineVersion: pipelineVersion,
        verifiedBefore: nil
      )

      if attempt < 3 {
        #expect(quarantinedCount == 0)
        #expect(pending.contains(pe.episode.id))
      } else {
        #expect(quarantinedCount == 1)
        #expect(!pending.contains(pe.episode.id))
      }
    }

    let revisedPipeline = EmbeddingPipelineVersion(
      embeddingRevision: pipelineVersion.embeddingRevision,
      recipeVersion: pipelineVersion.recipeVersion + 1
    )
    #expect(
      try await recommendationRepo.episodesNeedingEmbeddings(
        pipelineVersion: revisedPipeline,
        verifiedBefore: nil
      )
      .contains(pe.episode.id)
    )

    _ = try await appDB.unsafeTestDB.write { db in
      try Episode
        .withID(pe.episode.id)
        .updateAll(db, Episode.Columns.title.set(to: "Changed after quarantine"))
    }
    #expect(
      try await recommendationRepo.episodesNeedingEmbeddings(
        pipelineVersion: pipelineVersion,
        verifiedBefore: nil
      )
      .contains(pe.episode.id)
    )
  }

  @Test("v90 lets the next pass embed an episode the empty-title failure quarantined")
  func v90RetriesEmptyTitleQuarantine() async throws {
    let pe = try await createPodcastEpisode(title: "12:30", description: "Description body")
    #expect(EmbeddingService.cleanText(pe.episode.title).isEmpty)
    let embedding = Container.shared.useEmbeddable(ScriptedEmbeddable { _ in [1, 0, 0] })
    await embedding.requestAndLoadAssetsIfNeeded()
    let pipelineVersion = EmbeddingPipelineVersion(embeddingRevision: embedding.revision)
    for _ in 1...3 {
      _ = try await recommendationRepo.updateEmbeddingFailureState(
        failedEpisodeIDs: [pe.episode.id],
        succeededEpisodeIDs: [],
        pipelineVersion: pipelineVersion
      )
    }
    #expect(
      try await recommendationRepo.episodesNeedingEmbeddings(
        pipelineVersion: pipelineVersion,
        verifiedBefore: nil
      ) == []
    )

    try await appDB.unsafeTestDB.write { db in
      try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v90'")
    }
    try Schema.makeMigrator().migrate(appDB.unsafeTestDB)

    let pending = try await recommendationRepo.episodesNeedingEmbeddings(
      pipelineVersion: pipelineVersion,
      verifiedBefore: nil
    )
    #expect(pending == [pe.episode.id])
    let result = try await EmbeddingService.upsertEpisodeEmbeddings(
      forIDs: pending,
      embedding: embedding
    )
    #expect(result.failedEpisodeCount == 0)
    #expect(try await recommendationRepo.embedding(for: pe.episode.id) != nil)
  }

  @Test("includes episodes whose content updated after embedding creation")
  func staleContentIncluded() async throws {
    let pe = try await createPodcastEpisode(
      title: "Original",
      description: "Original desc",
      rating: .liked
    )
    try await insertEmbedding(for: pe.episode.id, revision: 1, backdated: true)

    // Trigger contentUpdatedAt by changing title
    _ = try await repo.upsertPodcastEpisodes([
      UnsavedPodcastEpisode(
        unsavedPodcast: try pe.podcast.toOriginalUnsavedPodcast(),
        unsavedEpisode: try Create.unsavedEpisode(
          guid: pe.episode.unsaved.guid,
          mediaURL: pe.episode.unsaved.mediaURL,
          title: "Updated Title",
          description: "Original desc"
        )
      )
    ])

    let result = try await recommendationRepo.episodesNeedingEmbeddings(revision: 1)
    #expect(result.contains(pe.episode.id))
  }

  @Test("newer episodes ordered before older episodes")
  func newerPubDateFirst() async throws {
    let older = try await createPodcastEpisode(pubDate: Date(timeIntervalSince1970: 1_000_000))
    let newer = try await createPodcastEpisode(pubDate: Date(timeIntervalSince1970: 2_000_000))

    let result = try await recommendationRepo.episodesNeedingEmbeddings(revision: 1)

    let newerIndex = try #require(result.firstIndex(of: newer.episode.id))
    let olderIndex = try #require(result.firstIndex(of: older.episode.id))
    #expect(newerIndex < olderIndex)
  }

  @Test("returns empty when no episodes exist")
  func emptyWhenNoEpisodes() async throws {
    let result = try await recommendationRepo.episodesNeedingEmbeddings(revision: 1)
    #expect(result.isEmpty)
  }

  @Test("empty podcast description becoming populated invalidates embeddings")
  func emptyToPopulatedPodcastDescription() async throws {
    let pe = try await createPodcastEpisode(
      podcastDescription: "",
      rating: .liked
    )
    try await insertEmbedding(for: pe.episode.id, revision: 1, backdated: true)

    // Populate the previously-empty podcast description. The podcast trigger
    // should fire on "" → "Now has content", pushing contentUpdatedAt past the
    // backdated embedding creationDate.
    _ = try await repo.upsertPodcastEpisodes([
      UnsavedPodcastEpisode(
        unsavedPodcast: try Create.unsavedPodcast(
          feedURL: pe.podcast.feedURL,
          title: pe.podcast.title,
          image: pe.podcast.image,
          description: "Now has content",
          link: pe.podcast.link
        ),
        unsavedEpisode: try pe.episode.toOriginalUnsavedEpisode()
      )
    ])

    let result = try await recommendationRepo.episodesNeedingEmbeddings(revision: 1)
    #expect(result.contains(pe.episode.id))
  }

  @Test("includes episodes whose podcast content updated after embedding creation")
  func podcastContentStaleIncluded() async throws {
    let pe = try await createPodcastEpisode(
      podcastDescription: "Original podcast desc",
      rating: .liked
    )
    try await insertEmbedding(for: pe.episode.id, revision: 1, backdated: true)

    // Trigger podcast contentUpdatedAt by changing podcast description
    _ = try await repo.upsertPodcastEpisodes([
      UnsavedPodcastEpisode(
        unsavedPodcast: try Create.unsavedPodcast(
          feedURL: pe.podcast.feedURL,
          title: pe.podcast.title,
          image: pe.podcast.image,
          description: "Changed podcast desc",
          link: pe.podcast.link
        ),
        unsavedEpisode: try pe.episode.toOriginalUnsavedEpisode()
      )
    ])

    let result = try await recommendationRepo.episodesNeedingEmbeddings(revision: 1)
    #expect(result.contains(pe.episode.id))
  }

  @Test("podcast title changes invalidate embeddings")
  func podcastTitleChangeIncluded() async throws {
    let pe = try await createPodcastEpisode(
      podcastDescription: "Stable podcast desc",
      rating: .liked
    )
    try await insertEmbedding(for: pe.episode.id, revision: 1, backdated: true)

    _ = try await repo.upsertPodcastEpisodes([
      UnsavedPodcastEpisode(
        unsavedPodcast: try Create.unsavedPodcast(
          feedURL: pe.podcast.feedURL,
          title: "Updated Podcast Title",
          image: pe.podcast.image,
          description: pe.podcast.description,
          link: pe.podcast.link
        ),
        unsavedEpisode: try pe.episode.toOriginalUnsavedEpisode()
      )
    ])

    let result = try await recommendationRepo.episodesNeedingEmbeddings(revision: 1)
    #expect(result.contains(pe.episode.id))
  }

  // MARK: - hasAnyEmbeddings Tests

  @Test("hasAnyEmbeddings is false with episodes but no embeddings")
  func hasAnyEmbeddingsEpisodesOnly() async throws {
    _ = try await createPodcastEpisode()
    let inputs = try await recommendationRepo.allScoringContextInputs(embeddingRevision: 1)
    #expect(!inputs.hasAnyEmbeddings)
  }

  @Test("hasAnyEmbeddings counts only embeddings of the requested revision")
  func hasAnyEmbeddingsMatchesRevision() async throws {
    let pe = try await createPodcastEpisode()
    try await insertEmbedding(for: pe.episode.id, revision: 1)

    let current = try await recommendationRepo.allScoringContextInputs(embeddingRevision: 1)
    #expect(current.hasAnyEmbeddings)
    let other = try await recommendationRepo.allScoringContextInputs(embeddingRevision: 2)
    #expect(!other.hasAnyEmbeddings)
  }

  // MARK: - allCandidateEpisodes Tests

  @Test("allCandidateEpisodes returns unrated unstarted unfinished unqueued episodes")
  func candidatesIncluded() async throws {
    let pe = try await createPodcastEpisode()
    try await insertEmbedding(for: pe.episode.id)
    let result = try await recommendationRepo.allCandidateEpisodes()
    #expect(result.map(\.id).contains(pe.episode.id))
  }

  @Test("allCandidateEpisodes omits rated episodes")
  func candidatesExcludeRated() async throws {
    let pe = try await createPodcastEpisode(rating: .loved)
    try await insertEmbedding(for: pe.episode.id)
    let result = try await recommendationRepo.allCandidateEpisodes()
    #expect(!result.map(\.id).contains(pe.episode.id))
  }

  @Test("allCandidateEpisodes omits finished episodes")
  func candidatesExcludeFinished() async throws {
    let pe = try await createPodcastEpisode(finishDate: Date())
    try await insertEmbedding(for: pe.episode.id)
    let result = try await recommendationRepo.allCandidateEpisodes()
    #expect(!result.map(\.id).contains(pe.episode.id))
  }

  @Test("allCandidateEpisodes omits queued episodes")
  func candidatesExcludeQueued() async throws {
    let pe = try await createPodcastEpisode(queueOrder: 1)
    try await insertEmbedding(for: pe.episode.id)
    let result = try await recommendationRepo.allCandidateEpisodes()
    #expect(!result.map(\.id).contains(pe.episode.id))
  }

  @Test("allCandidateEpisodes omits started episodes")
  func candidatesExcludeStarted() async throws {
    let pe = try await createPodcastEpisode(
      currentTime: CMTime(seconds: 60, preferredTimescale: 1)
    )
    try await insertEmbedding(for: pe.episode.id)
    let result = try await recommendationRepo.allCandidateEpisodes()
    #expect(!result.map(\.id).contains(pe.episode.id))
  }

  @Test("allCandidateEpisodes omits episodes without an embedding row")
  func candidatesExcludeUnembedded() async throws {
    let pe = try await createPodcastEpisode()
    let result = try await recommendationRepo.allCandidateEpisodes()
    #expect(!result.map(\.id).contains(pe.episode.id))
  }

  // MARK: - Mid-Delete FK Race Tests

  private func unsavedEmbedding(for episodeID: Episode.ID) -> UnsavedEpisodeEmbedding {
    UnsavedEpisodeEmbedding(
      episodeId: episodeID,
      vector: UnsavedEpisodeEmbedding.vectorData(from: [1.0, 0.0, 0.0]),
      sourceHash: "test-hash",
      embeddingRevision: 1,
      recipeVersion: EmbeddingService.recipeVersion,
      dimension: 3,
      verificationDate: Date()
    )
  }

  @Test("upsertEmbeddings skips an episode deleted mid-flight instead of failing")
  func upsertEmbeddingsSkipsDeletedEpisode() async throws {
    let pe = try await createPodcastEpisode()
    let unsaved = unsavedEmbedding(for: pe.episode.id)

    // The podcast — and, via cascade, its episode — is gone before the
    // embedding lands, mirroring a delete that races a foreground embedding.
    try await repo.deletePodcast(pe.podcast.id)

    try await recommendationRepo.upsertEmbeddings([unsaved])

    #expect(try await recommendationRepo.embedding(for: pe.episode.id) == nil)
  }

  @Test("upsertEmbeddings writes live episodes when a sibling was deleted mid-flight")
  func upsertEmbeddingsWritesLiveAlongsideDeleted() async throws {
    let live = try await createPodcastEpisode()
    let doomed = try await createPodcastEpisode()
    let batch = [
      unsavedEmbedding(for: live.episode.id),
      unsavedEmbedding(for: doomed.episode.id),
    ]

    try await repo.deletePodcast(doomed.podcast.id)

    try await recommendationRepo.upsertEmbeddings(batch)

    #expect(try await recommendationRepo.embedding(for: live.episode.id) != nil)
    #expect(try await recommendationRepo.embedding(for: doomed.episode.id) == nil)
  }

  @Test("upsertPodcastEmbeddings skips a podcast deleted mid-flight instead of failing")
  func upsertPodcastEmbeddingsSkipsDeletedPodcast() async throws {
    let pe = try await createPodcastEpisode()
    let unsaved = UnsavedPodcastEmbedding(
      podcastId: pe.podcast.id,
      vector: UnsavedPodcastEmbedding.vectorData(from: [1.0, 0.0, 0.0]),
      sourceHash: "test-hash",
      embeddingRevision: 1,
      dimension: 3
    )

    try await repo.deletePodcast(pe.podcast.id)

    try await recommendationRepo.upsertPodcastEmbeddings([unsaved])

    #expect(try await recommendationRepo.podcastEmbedding(for: pe.podcast.id) == nil)
  }

  // MARK: - embeddings(for:) Tests

  @Test("embeddings(for:) returns only the requested episodes, keyed by episodeId")
  func embeddingsForReturnsByEpisode() async throws {
    let a = try await createPodcastEpisode()
    let b = try await createPodcastEpisode()
    let c = try await createPodcastEpisode()
    try await insertEmbedding(for: a.episode.id)
    try await insertEmbedding(for: b.episode.id)

    let result = try await recommendationRepo.embeddings(
      for: [a.episode.id, b.episode.id, c.episode.id]
    )

    #expect(result.count == 2)
    #expect(result[id: a.episode.id]?.episodeId == a.episode.id)
    #expect(result[id: b.episode.id]?.episodeId == b.episode.id)
    #expect(result[id: c.episode.id] == nil)
  }

  @Test("embeddings(for:) returns empty for empty input")
  func embeddingsForEmptyInput() async throws {
    let pe = try await createPodcastEpisode()
    try await insertEmbedding(for: pe.episode.id)

    let result = try await recommendationRepo.embeddings(for: [])
    #expect(result.isEmpty)
  }

  // MARK: - podcasts(for:) Tests

  @Test("podcasts(for:) returns only the requested podcasts")
  func podcastsForReturnsRequested() async throws {
    let a = try await createPodcastEpisode()
    let b = try await createPodcastEpisode()
    let c = try await createPodcastEpisode()

    let result = try await recommendationRepo.podcasts(for: [a.podcast.id, b.podcast.id])

    #expect(result.count == 2)
    #expect(result[id: a.podcast.id]?.id == a.podcast.id)
    #expect(result[id: b.podcast.id]?.id == b.podcast.id)
    #expect(result[id: c.podcast.id] == nil)
  }

  @Test("podcasts(for:) returns empty for empty input")
  func podcastsForEmptyInput() async throws {
    _ = try await createPodcastEpisode()

    let result = try await recommendationRepo.podcasts(for: [])
    #expect(result.isEmpty)
  }

  // MARK: - podcastEmbeddings(for:) Tests

  private func insertPodcastEmbedding(for podcastID: Podcast.ID) async throws {
    try await recommendationRepo.upsertPodcastEmbeddings([
      UnsavedPodcastEmbedding(
        podcastId: podcastID,
        vector: UnsavedPodcastEmbedding.vectorData(from: [1.0, 0.0, 0.0]),
        sourceHash: "test-hash",
        embeddingRevision: 1,
        dimension: 3
      )
    ])
  }

  @Test("podcastEmbeddings(for:) returns only the requested podcasts, keyed by podcastId")
  func podcastEmbeddingsForReturnsByPodcast() async throws {
    let a = try await createPodcastEpisode()
    let b = try await createPodcastEpisode()
    let c = try await createPodcastEpisode()
    try await insertPodcastEmbedding(for: a.podcast.id)
    try await insertPodcastEmbedding(for: b.podcast.id)

    let result = try await recommendationRepo.podcastEmbeddings(
      for: [a.podcast.id, b.podcast.id, c.podcast.id]
    )

    #expect(result.count == 2)
    #expect(result[id: a.podcast.id]?.podcastId == a.podcast.id)
    #expect(result[id: b.podcast.id]?.podcastId == b.podcast.id)
    #expect(result[id: c.podcast.id] == nil)
  }

  @Test("podcastEmbeddings(for:) returns empty for empty input")
  func podcastEmbeddingsForEmptyInput() async throws {
    let pe = try await createPodcastEpisode()
    try await insertPodcastEmbedding(for: pe.podcast.id)

    let result = try await recommendationRepo.podcastEmbeddings(for: [])
    #expect(result.isEmpty)
  }

  // MARK: - touchEmbeddingVerification Tests

  private func insertEmbedding(
    for episodeID: Episode.ID,
    verificationDate: Date
  ) async throws {
    try await recommendationRepo.upsertEmbeddings([
      UnsavedEpisodeEmbedding(
        episodeId: episodeID,
        vector: UnsavedEpisodeEmbedding.vectorData(from: [1.0, 0.0, 0.0]),
        sourceHash: "test-hash",
        embeddingRevision: 1,
        recipeVersion: EmbeddingService.recipeVersion,
        dimension: 3,
        verificationDate: verificationDate
      )
    ])
  }

  @Test("touchEmbeddingVerification advances verificationDate for the given episodes")
  func touchAdvancesVerificationDate() async throws {
    let pe = try await createPodcastEpisode()
    let original = Date(timeIntervalSince1970: 1_000_000)
    try await insertEmbedding(for: pe.episode.id, verificationDate: original)

    let touchDate = Date()
    try await recommendationRepo.touchEmbeddingVerification(
      forEpisodeIDs: [pe.episode.id],
      at: touchDate
    )

    let updated = try #require(try await recommendationRepo.embedding(for: pe.episode.id))
    #expect(updated.verificationDate.approximatelyEquals(touchDate))
    #expect(!updated.verificationDate.approximatelyEquals(original))
  }

  @Test("touchEmbeddingVerification with empty episode IDs leaves rows untouched")
  func touchEmptyInputNoOp() async throws {
    let pe = try await createPodcastEpisode()
    let original = Date(timeIntervalSince1970: 1_000_000)
    try await insertEmbedding(for: pe.episode.id, verificationDate: original)

    try await recommendationRepo.touchEmbeddingVerification(forEpisodeIDs: [], at: Date())

    let unchanged = try #require(try await recommendationRepo.embedding(for: pe.episode.id))
    #expect(unchanged.verificationDate.approximatelyEquals(original))
  }
}
