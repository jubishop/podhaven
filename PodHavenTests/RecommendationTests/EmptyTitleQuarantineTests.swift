// Copyright Justin Bishop, 2027

import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of episodes an empty title quarantined", .container)
struct EmptyTitleQuarantineTests {
  @DynamicInjected(\.appDB) private var appDB
  @DynamicInjected(\.recommendationRepo) private var recommendationRepo
  @DynamicInjected(\.repo) private var repo

  @Test("v90 lets the next pass embed an episode the empty-title failure quarantined")
  func v90RetriesEmptyTitleQuarantine() async throws {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [
          try Create.unsavedEpisode(title: "12:30", description: "Description body")
        ]
      )
    )
    let episode = try #require(series.episodes.first)
    #expect(EmbeddingService.cleanText(episode.title).isEmpty)
    let embedding = Container.shared.useEmbeddable(ScriptedEmbeddable { _ in [1, 0, 0] })
    await embedding.requestAndLoadAssetsIfNeeded()
    let pipelineVersion = EmbeddingPipelineVersion(embeddingRevision: embedding.revision)
    for _ in 1...3 {
      _ = try await recommendationRepo.updateEmbeddingFailureState(
        failedEpisodeIDs: [episode.id],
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
    #expect(pending == [episode.id])
    let result = try await EmbeddingService.upsertEpisodeEmbeddings(
      forIDs: pending,
      embedding: embedding
    )
    #expect(result.failedEpisodeCount == 0)
    #expect(try await recommendationRepo.embedding(for: episode.id) != nil)
  }
}
