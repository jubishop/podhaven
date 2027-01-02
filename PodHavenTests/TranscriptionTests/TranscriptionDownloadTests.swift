// Copyright Justin Bishop, 2026

import FactoryKit
import PodHavenData
import PodHavenKitTesting
import SwiftUI
import Testing

@testable import PodHaven

@Suite("of transcribing what the cache downloads", .container, .timeLimit(.minutes(5)))
struct TranscriptionDownloadTests {
  @Test("an uncached episode is downloaded, awaited, then transcribed")
  func downloadsUncachedEpisodeBeforeTranscribing() async throws {
    TranscriptionHelpers.stubSpeech(
      phrases: [FakeSpeechTranscriptionResult(phrase: "hello", startSeconds: 0, endSeconds: 60)]
    )
    let repo = Container.shared.repo()
    let queue = Container.shared.transcriptionQueue()
    let processor = Container.shared.transcriptionProcessor()

    let podcastEpisode = try await Create.podcastEpisode()

    try await queue.enqueue(podcastEpisode.id)
    processor.handleScenePhaseChange(to: .active)

    // The processor starts the download and suspends until it completes;
    // driving the background finish must resume it without any clock advance.
    let taskID = try await CacheHelpers.waitForDownloadTask(podcastEpisode.id)
    try await CacheHelpers.waitForResumed(taskID)
    try await CacheHelpers.simulateBackgroundFinish(taskID)

    try await Wait.until(
      { queue.episodeIDs.isEmpty },
      { "queue did not drain after download finished: \(queue.episodeIDs)" }
    )

    let segments = try await repo.episode(podcastEpisode.id)?.decodedTranscript?.segments
    #expect(segments?.first?.text == "hello")

    processor.handleScenePhaseChange(to: .background)
  }

  @Test("a stranded downloading flag restarts the download before transcribing")
  func strandedDownloadingFlagRestartsDownloadBeforeTranscribing() async throws {
    TranscriptionHelpers.stubSpeech(
      phrases: [FakeSpeechTranscriptionResult(phrase: "hello", startSeconds: 0, endSeconds: 60)]
    )
    let repo = Container.shared.repo()
    let queue = Container.shared.transcriptionQueue()
    let processor = Container.shared.transcriptionProcessor()

    let podcastEpisode = try await Create.podcastEpisode()
    try await repo.updateDownloading(podcastEpisode.id, downloading: true)

    try await queue.enqueue(podcastEpisode.id)
    processor.handleScenePhaseChange(to: .active)
    defer { processor.handleScenePhaseChange(to: .background) }

    let taskID = try await CacheHelpers.waitForDownloadTask(podcastEpisode.id)
    try await CacheHelpers.waitForResumed(taskID)
    try await CacheHelpers.simulateBackgroundFinish(taskID)

    try await Wait.until(
      { queue.episodeIDs.isEmpty },
      { "queue did not drain after stranded download restarted: \(queue.episodeIDs)" }
    )

    let segments = try await repo.episode(podcastEpisode.id)?.decodedTranscript?.segments
    #expect(segments?.first?.text == "hello")
  }
}
