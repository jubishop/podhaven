// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKitTesting
import Testing

@Suite("of episode reads that skip transcripts", .container)
struct TranscriptFreeEpisodeReadTests {
  @DynamicInjected(\.publisherTranscriptImportStore) private var importStore
  @DynamicInjected(\.recommendationRepo) private var recommendationRepo
  @DynamicInjected(\.repo) private var repo

  private let reference = PublisherTranscriptReference(
    url: URL.valid("https://example.com/transcript.json"),
    mimeType: "application/json",
    language: "en"
  )

  @Test("the cache purge's cached-episode read selects no transcript")
  func cachedEpisodes() async throws {
    _ = try await insertTranscribedEpisode()

    let (cachedEpisodes, selects) = try await SelectTrace.during {
      try await repo.cachedEpisodes()
    }

    #expect(cachedEpisodes.count == 1)
    #expect(selects.readsEpisodes, "\(selects.sql)")
    #expect(!selects.selectsTranscript, "\(selects.sql)")
  }

  @Test("podcast deletion selects no transcript")
  func podcastDeletion() async throws {
    let episode = try await insertTranscribedEpisode()

    let (deletion, selects) = try await SelectTrace.during {
      try await repo.deleteStoredPodcasts([episode.podcastID])
    }

    #expect(deletion.deletedCount == 1)
    #expect(selects.readsEpisodes, "\(selects.sql)")
    #expect(!selects.selectsTranscript, "\(selects.sql)")
  }

  @Test("embedding hydration selects no transcript")
  func embeddingHydration() async throws {
    let episode = try await insertTranscribedEpisode()

    let (episodes, selects) = try await SelectTrace.during {
      try await recommendationRepo.episodes(for: [episode.id])
    }

    #expect(episodes.map(\.id) == [episode.id])
    #expect(selects.readsEpisodes, "\(selects.sql)")
    #expect(!selects.selectsTranscript, "\(selects.sql)")
  }

  @Test("publisher transcript reference checks select no transcript")
  func publisherReferenceChecks() async throws {
    let episode = try await insertTranscribedEpisode()
    let job = PublisherTranscriptImportJob(episodeId: episode.id, nextAttemptAt: Date())

    let (results, selects) = try await SelectTrace.during {
      let stored = try await repo.storePublisherTranscriptIfReferencesCurrent(
        episode.id,
        imported: PublisherTranscriptImport(transcript: transcript, source: reference),
        expectedReferences: [reference]
      )
      let removed = try await importStore.remove(job, ifReferencesMatch: [reference])
      return (stored: stored, removed: removed)
    }

    #expect(!results.stored)
    #expect(!results.removed)
    #expect(selects.readsEpisodes, "\(selects.sql)")
    #expect(!selects.selectsTranscript, "\(selects.sql)")
  }

  // MARK: - Helpers

  private var transcript: Transcript {
    Transcript(
      segments: [TranscriptSegment(start: 0, end: 1, text: "hello")],
      locale: "en-US",
      createdAt: Date(timeIntervalSince1970: 0)
    )
  }

  private func insertTranscribedEpisode() async throws -> Episode {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [
          try Create.unsavedEpisode(
            cachedFilename: "transcribed.mp3",
            transcript: try transcript.jsonString(),
            publisherTranscriptReferences: [reference]
          )
        ]
      )
    )
    return try #require(series.episodes.first)
  }
}
