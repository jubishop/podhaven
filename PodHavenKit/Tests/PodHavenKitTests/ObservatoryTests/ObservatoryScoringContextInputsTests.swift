// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import OrderedCollections
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@Suite("of Observatory scoringContextInputs tests", .container)
actor ObservatoryScoringContextInputsTests {
  @DynamicInjected(\.observatory) private var observatory
  @DynamicInjected(\.recommendationRepo) private var recommendationRepo
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.appDB) private var appDB

  private static let embeddingRevision = 1
  private static let pipelineVersion = EmbeddingPipelineVersion(
    embeddingRevision: embeddingRevision
  )

  // MARK: - Helpers

  private func scoringContextInputs() -> AsyncValueObservation<ScoringContextInputs> {
    observatory.scoringContextInputsWithoutPartialSignals(pipelineVersion: Self.pipelineVersion)
  }

  private func upsertEpisode(
    podcast: Podcast,
    title: String,
    rating: EpisodeRating? = nil,
    finishDate: Date? = nil,
    pubDate: Date = Date()
  ) async throws -> Episode {
    let unsavedPodcast = try Create.unsavedPodcast(
      feedURL: podcast.feedURL,
      title: podcast.title,
      image: podcast.image,
      description: podcast.description
    )
    let unsavedEpisode = try Create.unsavedEpisode(
      title: title,
      pubDate: pubDate,
      duration: CMTime(seconds: 1800, preferredTimescale: 1),
      finishDate: finishDate,
      rating: rating,
      ratingDate: rating != nil ? Date() : nil
    )
    let podcastEpisodes = try await repo.upsertPodcastEpisodes([
      UnsavedPodcastEpisode(unsavedPodcast: unsavedPodcast, unsavedEpisode: unsavedEpisode)
    ])
    return try #require(podcastEpisodes.first?.episode)
  }

  private func insertPodcast(
    title: String = String.random()
  ) async throws -> Podcast {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(title: title),
        unsavedEpisodes: []
      )
    )
    return series.podcast
  }

  private func upsertEmbedding(
    for episode: Episode,
    vector: [Float] = [1, 0, 0],
    revision: Int = embeddingRevision,
    recipeVersion: Int = EmbeddingPipelineVersion.currentRecipe
  ) async throws {
    let data = UnsavedEpisodeEmbedding.vectorData(from: vector)
    try await recommendationRepo.upsertEmbeddings([
      UnsavedEpisodeEmbedding(
        episodeId: episode.id,
        vector: data,
        sourceHash: "hash-\(episode.id)",
        embeddingRevision: revision,
        recipeVersion: recipeVersion,
        dimension: vector.count,
        verificationDate: Date()
      )
    ])
  }

  // MARK: - Tests

  @Test("emits empty inputs when DB has no signal episodes")
  func emptyState() async throws {
    let inputs = try await scoringContextInputs().get()
    #expect(inputs.ratedSignals.isEmpty)
    #expect(inputs.signalEmbeddings.isEmpty)
    #expect(!inputs.hasAnyEmbeddings)
    #expect(inputs.currentRecipeEmbeddingCount == 0)
    #expect(inputs.freshnessCadences.isEmpty)
  }

  @Test("manual cadence wins over inference for the same podcast")
  func manualCadenceWinsOverInference() async throws {
    let now = Date()
    let manualPodcast = try await insertPodcast(title: "News")
    var manualSettings = PodcastSettings.defaults
    manualSettings.freshnessCadence = .evergreen
    _ = try await repo.updatePodcastSettings(manualPodcast.id, manualSettings)
    // Daily-spaced episodes that would otherwise infer to .daily.
    for index in 0..<5 {
      _ = try await upsertEpisode(
        podcast: manualPodcast,
        title: "Episode \(index)",
        pubDate: now.addingTimeInterval(-Double(index) * 86400)
      )
    }

    let inputs = try await scoringContextInputs().get()
    #expect(inputs.freshnessCadences[manualPodcast.id] == .evergreen)
  }

  @Test("infers daily cadence from daily-spaced pubDates")
  func infersDailyCadence() async throws {
    let now = Date()
    let podcast = try await insertPodcast(title: "Daily News")
    for index in 0..<5 {
      _ = try await upsertEpisode(
        podcast: podcast,
        title: "Episode \(index)",
        pubDate: now.addingTimeInterval(-Double(index) * 86400)
      )
    }

    let inputs = try await scoringContextInputs().get()
    #expect(inputs.freshnessCadences[podcast.id] == .daily)
  }

  @Test("infers weekly cadence from week-spaced pubDates")
  func infersWeeklyCadence() async throws {
    let now = Date()
    let podcast = try await insertPodcast(title: "Weekly Show")
    for index in 0..<5 {
      _ = try await upsertEpisode(
        podcast: podcast,
        title: "Episode \(index)",
        pubDate: now.addingTimeInterval(-Double(index) * 7 * 86400)
      )
    }

    let inputs = try await scoringContextInputs().get()
    #expect(inputs.freshnessCadences[podcast.id] == .weekly)
  }

  @Test("infers from spacing for dormant podcasts, ignoring episode recency")
  func infersFromSpacingForDormant() async throws {
    let now = Date()
    let podcast = try await insertPodcast(title: "Wrapped Serial")
    // Most recent episode is 200 days old, but historical spacing was weekly.
    // Recency is irrelevant: a dormant weekly show stays .weekly.
    for index in 0..<5 {
      _ = try await upsertEpisode(
        podcast: podcast,
        title: "Episode \(index)",
        pubDate: now.addingTimeInterval(-Double(200 + index * 7) * 86400)
      )
    }

    let inputs = try await scoringContextInputs().get()
    #expect(inputs.freshnessCadences[podcast.id] == .weekly)
  }

  @Test("falls back to default cadence with insufficient pubDates")
  func defaultCadenceWhenTooFewEpisodes() async throws {
    let podcast = try await insertPodcast(title: "Brand New")
    _ = try await upsertEpisode(podcast: podcast, title: "Only one")

    let inputs = try await scoringContextInputs().get()
    #expect(inputs.freshnessCadences[podcast.id] == .default)
  }

  @Test("podcasts without any episodes are absent from the cadence map")
  func absentWhenNoEpisodesAndAuto() async throws {
    let podcast = try await insertPodcast(title: "Empty")
    let inputs = try await scoringContextInputs().get()
    #expect(inputs.freshnessCadences[podcast.id] == nil)
  }

  @Test("re-emits when a freshness cadence flips between manual and auto")
  func reEmitsOnFreshnessCadenceChange() async throws {
    let now = Date()
    let podcast = try await insertPodcast(title: "Tunable")
    // Three weekly-spaced episodes so the auto branch resolves to .weekly
    // (distinct from the .daily we'll switch to manually).
    for index in 0..<3 {
      _ = try await upsertEpisode(
        podcast: podcast,
        title: "Episode \(index)",
        pubDate: now.addingTimeInterval(-Double(index) * 7 * 86400)
      )
    }

    let podcastID = podcast.id
    let cadence = ThreadSafe<FreshnessCadence?>(nil)
    let task = Task {
      do {
        for try await inputs in scoringContextInputs() {
          cadence(inputs.freshnessCadences[podcastID])
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }
    try await Wait.until(
      { cadence() == .weekly },
      { "Expected initial inferred .weekly, got \(String(describing: cadence()))" }
    )

    var settings = PodcastSettings.defaults
    settings.freshnessCadence = .daily
    _ = try await repo.updatePodcastSettings(podcast.id, settings)
    try await Wait.until(
      { cadence() == .daily },
      { "Expected manual .daily, got \(String(describing: cadence()))" }
    )

    settings.freshnessCadence = .evergreen
    _ = try await repo.updatePodcastSettings(podcast.id, settings)
    try await Wait.until(
      { cadence() == .evergreen },
      { "Expected manual .evergreen, got \(String(describing: cadence()))" }
    )

    settings.freshnessCadence = nil
    _ = try await repo.updatePodcastSettings(podcast.id, settings)
    try await Wait.until(
      { cadence() == .weekly },
      { "Expected re-inferred .weekly, got \(String(describing: cadence()))" }
    )
  }

  @Test("emits rated signals projected from rated episodes; finished alone is not a signal")
  func projectsSignalsAndEmbeddings() async throws {
    let podcast = try await insertPodcast()
    let loved = try await upsertEpisode(podcast: podcast, title: "Loved", rating: .loved)
    // Finished but unrated, no playback bitmap → not a signal anymore.
    let finished = try await upsertEpisode(
      podcast: podcast,
      title: "Finished",
      finishDate: Date()
    )
    let unrated = try await upsertEpisode(podcast: podcast, title: "Unrated")
    try await upsertEmbedding(for: loved, vector: [1, 0, 0])

    let inputs = try await scoringContextInputs().get()

    #expect(inputs.ratedSignals.count == 1)
    let lovedSignal = try #require(inputs.ratedSignals.first { $0.id == loved.id })
    #expect(lovedSignal.rating == .loved)
    #expect(lovedSignal.podcastID == loved.podcastID)
    #expect(lovedSignal.ratingDate != nil)

    #expect(inputs.ratedSignals.contains { $0.id == finished.id } == false)
    #expect(inputs.ratedSignals.contains { $0.id == unrated.id } == false)

    #expect(inputs.signalEmbeddings.count == 1)
    let lovedEmbedding = try #require(inputs.signalEmbeddings[id: loved.id])
    #expect(lovedEmbedding.dimension == 3)
    #expect(lovedEmbedding.floatVector == [1, 0, 0])
    #expect(inputs.signalEmbeddings[id: finished.id] == nil)
    #expect(inputs.currentRecipeEmbeddingCount == 1)
  }

  @Test("an episode with a real playback bitmap appears as a partial signal in the rebuild path")
  func partialSignalFromBitmap() async throws {
    let podcast = try await insertPodcast()
    let episode = try await upsertEpisode(podcast: podcast, title: "Played")

    try await repo.updatePlayback(
      episode.id,
      currentTime: CMTime.seconds(600),
      playedFrom: CMTime.seconds(0),
      now: Date()
    )

    // Partial signals are filled in by the engine's rebuild path
    // (`RecommendationRepo.allScoringContextInputs(pipelineVersion:)`), not by
    // the GRDB observation —
    // playback columns are deliberately excluded from the observation's
    // tracked region.
    let inputs = try await recommendationRepo.allScoringContextInputs(
      pipelineVersion: Self.pipelineVersion
    )
    #expect(inputs.partialSignals.count == 1)
    #expect(inputs.partialSignals.first?.id == episode.id)
  }

  @Test("updatePlayback writes do not wake the scoringContextInputs observation")
  func updatePlaybackDoesNotReEmit() async throws {
    let podcast = try await insertPodcast()
    let rated = try await upsertEpisode(podcast: podcast, title: "Loved", rating: .loved)
    try await upsertEmbedding(for: rated)
    let played = try await upsertEpisode(podcast: podcast, title: "Played")

    let emissionCount = Counter()
    let task = Task {
      do {
        for try await _ in scoringContextInputs() {
          await emissionCount.increment()
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }
    try await emissionCount.wait(for: 1)

    // Each updatePlayback writes currentTime, maxPlaybackTime, lastPlayedDate,
    // and playbackCoverage. None of those columns belong to the tracked
    // region, so a burst of ticks must not produce a single re-emission.
    for second in stride(from: 3, through: 60, by: 3) {
      _ = try await repo.updatePlayback(
        played.id,
        currentTime: CMTime.seconds(Double(second)),
        playedFrom: CMTime.seconds(Double(second - 3)),
        now: Date()
      )
    }

    try await Wait.until(
      maxAttempts: 50,
      { await emissionCount.maxValue == 1 },
      {
        "Expected exactly one emission across playback ticks, "
          + "got \(await emissionCount.maxValue)"
      }
    )
  }

  // MARK: - embeddingWorkSignal()

  @Test("updatePlayback writes do not wake the embeddingWorkSignal observation")
  func updatePlaybackDoesNotWakeEmbeddingSignal() async throws {
    let podcast = try await insertPodcast()
    let played = try await upsertEpisode(podcast: podcast, title: "Played")

    let emissionCount = Counter()
    let task = Task {
      do {
        for try await _ in observatory.embeddingWorkSignal() {
          await emissionCount.increment()
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }
    try await emissionCount.wait(for: 1)

    // The signal tracks only MAX(contentUpdatedAt); playback writes touch
    // currentTime/maxPlaybackTime/lastPlayedDate/playbackCoverage, none of which
    // belong to the tracked region, so a tick burst must not re-emit.
    for second in stride(from: 3, through: 60, by: 3) {
      _ = try await repo.updatePlayback(
        played.id,
        currentTime: CMTime.seconds(Double(second)),
        playedFrom: CMTime.seconds(Double(second - 3)),
        now: Date()
      )
    }

    try await Wait.until(
      maxAttempts: 50,
      { await emissionCount.maxValue == 1 },
      {
        "Expected exactly one emission across playback ticks, "
          + "got \(await emissionCount.maxValue)"
      }
    )
  }

  @Test("a new episode wakes the embeddingWorkSignal observation")
  func newEpisodeWakesEmbeddingSignal() async throws {
    let podcast = try await insertPodcast()

    let emissionCount = Counter()
    let task = Task {
      do {
        for try await _ in observatory.embeddingWorkSignal() {
          await emissionCount.increment()
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }
    // First emission has no episodes, so latestEpisodeContentUpdate is nil.
    try await emissionCount.wait(for: 1)

    // Inserting an episode moves the tracked MAX from nil to a date — a distinct
    // value that survives `removeDuplicates()` regardless of timestamp
    // resolution — so the signal must re-emit.
    _ = try await upsertEpisode(podcast: podcast, title: "First")
    try await emissionCount.wait(for: 2)
  }

  @Test("currentRecipeEmbeddingCount counts non-signal episodes too")
  func currentRecipeEmbeddingCountCoversCandidatesToo() async throws {
    let podcast = try await insertPodcast()
    let candidate = try await upsertEpisode(podcast: podcast, title: "Candidate")
    try await upsertEmbedding(for: candidate)

    let inputs = try await scoringContextInputs().get()
    #expect(inputs.ratedSignals.isEmpty)
    #expect(inputs.signalEmbeddings.isEmpty)
    #expect(inputs.hasAnyEmbeddings)
    #expect(inputs.currentRecipeEmbeddingCount == 1)
  }

  @Test("leaves out embeddings from other revisions")
  func leavesOutOtherRevisionEmbeddings() async throws {
    let podcast = try await insertPodcast()
    let staleSignal = try await upsertEpisode(podcast: podcast, title: "Loved", rating: .loved)
    try await upsertEmbedding(for: staleSignal, revision: Self.embeddingRevision + 1)
    let staleCandidate = try await upsertEpisode(podcast: podcast, title: "Stale")
    try await upsertEmbedding(for: staleCandidate, revision: Self.embeddingRevision + 1)
    let currentCandidate = try await upsertEpisode(podcast: podcast, title: "Current")
    try await upsertEmbedding(for: currentCandidate)

    let inputs = try await scoringContextInputs().get()
    #expect(inputs.ratedSignals.map(\.id) == [staleSignal.id])
    #expect(inputs.signalEmbeddings.isEmpty)
    #expect(inputs.currentRecipeEmbeddingCount == 1)
  }

  @Test("keeps older-recipe embeddings but counts only current-recipe rows")
  func countsOnlyCurrentRecipeEmbeddings() async throws {
    let podcast = try await insertPodcast()
    let olderSignal = try await upsertEpisode(podcast: podcast, title: "Loved", rating: .loved)
    try await upsertEmbedding(
      for: olderSignal,
      recipeVersion: EmbeddingPipelineVersion.currentRecipe - 1
    )
    let olderCandidate = try await upsertEpisode(podcast: podcast, title: "Older")
    try await upsertEmbedding(
      for: olderCandidate,
      recipeVersion: EmbeddingPipelineVersion.currentRecipe - 1
    )

    let olderOnly = try await scoringContextInputs().get()
    #expect(olderOnly.signalEmbeddings.map(\.episodeId) == [olderSignal.id])
    #expect(olderOnly.hasAnyEmbeddings)
    #expect(olderOnly.currentRecipeEmbeddingCount == 0)

    let currentCandidate = try await upsertEpisode(podcast: podcast, title: "Current")
    try await upsertEmbedding(for: currentCandidate)

    let mixed = try await scoringContextInputs().get()
    #expect(mixed.signalEmbeddings.map(\.episodeId) == [olderSignal.id])
    #expect(mixed.currentRecipeEmbeddingCount == 1)
  }

  @Test("re-emits when a row is re-embedded under the current revision")
  func reEmitsOnReembedding() async throws {
    let podcast = try await insertPodcast()
    let candidate = try await upsertEpisode(podcast: podcast, title: "Candidate")
    try await upsertEmbedding(for: candidate, revision: Self.embeddingRevision + 1)

    let embeddingCount = Counter(initialValue: -1)
    let task = Task {
      do {
        for try await inputs in scoringContextInputs() {
          await embeddingCount(inputs.currentRecipeEmbeddingCount)
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }
    try await embeddingCount.wait(for: 0)

    try await upsertEmbedding(for: candidate)

    try await embeddingCount.wait(for: 1)
  }

  @Test("re-emits when a row is re-embedded in place under the current recipe")
  func reEmitsOnRecipeReembedding() async throws {
    let podcast = try await insertPodcast()
    let candidate = try await upsertEpisode(podcast: podcast, title: "Candidate")
    try await upsertEmbedding(
      for: candidate,
      recipeVersion: EmbeddingPipelineVersion.currentRecipe - 1
    )

    let embeddingCount = Counter(initialValue: -1)
    let task = Task {
      do {
        for try await inputs in scoringContextInputs() {
          await embeddingCount(inputs.currentRecipeEmbeddingCount)
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }
    try await embeddingCount.wait(for: 0)

    try await upsertEmbedding(for: candidate)

    try await embeddingCount.wait(for: 1)
  }

  @Test("re-emits when a new rating arrives")
  func reEmitsOnNewRating() async throws {
    let podcast = try await insertPodcast()
    let episode = try await upsertEpisode(podcast: podcast, title: "Eventually liked")

    let signalCount = Counter()
    let task = Task {
      do {
        for try await inputs in scoringContextInputs() {
          await signalCount(inputs.ratedSignals.count)
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }
    try await Wait.until(
      { await signalCount.value == 0 },
      { "Expected initial empty emission" }
    )

    _ = try await repo.updateRating(episode.id, rating: .liked)

    try await Wait.until(
      { await signalCount.value == 1 },
      { "Expected re-emission with one signal, got \(await signalCount.value)" }
    )
  }

  @Test("re-emits when a signal embedding is upserted")
  func reEmitsOnEmbedding() async throws {
    let podcast = try await insertPodcast()
    let episode = try await upsertEpisode(podcast: podcast, title: "Loved", rating: .loved)

    let embeddingCount = Counter()
    let task = Task {
      do {
        for try await inputs in scoringContextInputs() {
          await embeddingCount(inputs.signalEmbeddings.count)
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }
    try await Wait.until(
      { await embeddingCount.value == 0 },
      { "Expected initial emission with no embeddings" }
    )

    try await upsertEmbedding(for: episode)

    try await Wait.until(
      { await embeddingCount.value == 1 },
      { "Expected re-emission with one embedding, got \(await embeddingCount.value)" }
    )
  }

  @Test("re-emits when an embedding is upserted for an unrated/partial-listen episode")
  func reEmitsOnPartialEpisodeEmbedding() async throws {
    // Establish a state where the embedding table is already non-empty so a
    // pure Bool flag cannot distinguish "an embedding for some other
    // episode just landed." Adding the partial-listen embedding must still
    // wake the observation; otherwise the engine never rebuilds with that
    // new vector.
    let podcast = try await insertPodcast()
    let rated = try await upsertEpisode(podcast: podcast, title: "Loved", rating: .loved)
    try await upsertEmbedding(for: rated)

    let emissionCount = Counter()
    let task = Task {
      do {
        for try await _ in scoringContextInputs() {
          await emissionCount.increment()
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }
    try await emissionCount.wait(for: 1)

    let partial = try await upsertEpisode(podcast: podcast, title: "Played")
    try await upsertEmbedding(for: partial)

    try await Wait.until(
      { await emissionCount.value == 2 },
      {
        "Expected re-emission for partial-episode embedding, "
          + "got \(await emissionCount.value)"
      }
    )
  }

  @Test("re-emits with signal removed when a rating is cleared")
  func reEmitsOnRatingCleared() async throws {
    let podcast = try await insertPodcast()
    let episode = try await upsertEpisode(podcast: podcast, title: "Loved", rating: .loved)

    let signalCount = Counter()
    let task = Task {
      do {
        for try await inputs in scoringContextInputs() {
          await signalCount(inputs.ratedSignals.count)
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }
    try await Wait.until(
      { await signalCount.value == 1 },
      { "Expected initial emission with one signal" }
    )

    _ = try await repo.updateRating(episode.id, rating: nil)

    try await Wait.until(
      { await signalCount.value == 0 },
      { "Expected re-emission with zero signals, got \(await signalCount.value)" }
    )
  }

  @Test("re-emits when a signal embedding is deleted")
  func reEmitsOnEmbeddingDeleted() async throws {
    let podcast = try await insertPodcast()
    let episode = try await upsertEpisode(podcast: podcast, title: "Loved", rating: .loved)
    try await upsertEmbedding(for: episode)

    let embeddingCount = Counter()
    let task = Task {
      do {
        for try await inputs in scoringContextInputs() {
          await embeddingCount(inputs.signalEmbeddings.count)
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }
    try await Wait.until(
      { await embeddingCount.value == 1 },
      { "Expected initial emission with one embedding" }
    )

    try await appDB.unsafeTestDB.write { db in
      try db.execute(
        sql: "DELETE FROM episodeEmbedding WHERE episodeId = ?",
        arguments: [episode.id]
      )
    }

    try await Wait.until(
      { await embeddingCount.value == 0 },
      { "Expected re-emission with zero embeddings, got \(await embeddingCount.value)" }
    )
  }

  @Test("does not re-emit on playback-path or unrelated column changes")
  func skipsIrrelevantChanges() async throws {
    // Seed both tracking branches: a manual-cadence podcast with a signal
    // episode + embedding (covers the signal projection + embedding fetch)
    // AND auto-cadence podcasts with multiple episodes (covers the
    // pubDate-window SQL).
    let manualPodcast = try await insertPodcast(title: "Manual")
    var manualSettings = PodcastSettings.defaults
    manualSettings.freshnessCadence = .weekly
    _ = try await repo.updatePodcastSettings(manualPodcast.id, manualSettings)
    let signalEpisode = try await upsertEpisode(
      podcast: manualPodcast,
      title: "Loved",
      rating: .loved
    )
    try await upsertEmbedding(for: signalEpisode)

    let autoPodcastA = try await insertPodcast(title: "Auto A")
    let autoEpisodeA1 = try await upsertEpisode(podcast: autoPodcastA, title: "A1")
    let autoEpisodeA2 = try await upsertEpisode(podcast: autoPodcastA, title: "A2")
    let autoPodcastB = try await insertPodcast(title: "Auto B")
    let autoEpisodeB1 = try await upsertEpisode(podcast: autoPodcastB, title: "B1")

    let emissionCount = Counter()
    let task = Task {
      do {
        for try await _ in scoringContextInputs() {
          await emissionCount.increment()
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }
    try await emissionCount.wait(for: 1)

    // Episode columns the scoring context's GRDB observation never reads
    // (currentTime, duration, cachedFilename, saveInCache). Without an
    // explicit refresh poke, none of these should fire a re-emission, even
    // for the rated signal episode.
    let allEpisodeIDs = [
      signalEpisode.id, autoEpisodeA1.id, autoEpisodeA2.id, autoEpisodeB1.id,
    ]
    for episodeID in allEpisodeIDs {
      _ = try await repo.updateCurrentTime(episodeID, currentTime: CMTime.seconds(30))
      _ = try await repo.updateDuration(
        episodeID,
        duration: CMTime(seconds: 1900, preferredTimescale: 1)
      )
      _ = try await repo.updateCachedFilename(episodeID, cachedFilename: "f-\(episodeID).mp3")
      _ = try await repo.updateSaveInCache(episodeID, saveInCache: true)
    }

    // Podcast columns the scoring context never reads.
    let noisySettings = PodcastSettings(
      defaultPlaybackRate: 1.5,
      queueAllEpisodes: .onTop,
      autoQueueLimit: nil,
      cacheAllEpisodes: .save,
      alwaysTranscribeNewEpisodes: true,
      notifyNewEpisodes: true,
      freshnessCadence: .weekly
    )
    let now = Date()
    for podcastID in [manualPodcast.id, autoPodcastA.id, autoPodcastB.id] {
      _ = try await repo.updatePodcastSettings(podcastID, noisySettings)
    }
    try await repo.updateLastUpdates(
      [manualPodcast.id, autoPodcastA.id, autoPodcastB.id].map { ($0, now, nil) }
    )

    try await Wait.until(
      maxAttempts: 50,
      {
        await emissionCount.maxValue == 1
      },
      {
        "Expected exactly one emission after irrelevant updates, "
          + "got \(await emissionCount.maxValue)"
      }
    )
  }
}
