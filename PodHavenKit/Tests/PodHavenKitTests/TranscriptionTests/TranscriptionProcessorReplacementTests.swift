// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import GRDB
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Semaphore
import SwiftUI
import Testing

@Suite("of TranscriptionProcessor publisher replacements", .container, .timeLimit(.minutes(5)))
struct TranscriptionProcessorReplacementTests {
  @Test("queue reorder preserves forced replacement intent")
  func reorderPreservesReplacementIntent() async throws {
    let replacementEpisode = try await Create.podcastEpisode()
    let ordinaryEpisode = try await Create.podcastEpisode()
    try await TranscriptionHelpers.insertForcedReplacement(replacementEpisode.id)
    let queue = Container.shared.transcriptionQueue()
    await queue.waitUntilLoaded()
    try await queue.enqueue(ordinaryEpisode.id)

    #expect(
      try await queue.reorder([ordinaryEpisode.id, replacementEpisode.id])
    )

    let workMode = try await Container.shared.appDB().unsafeTestDB
      .read { db in
        try String.fetchOne(
          db,
          sql: """
            SELECT workMode
            FROM episodeTranscriptionQueue
            WHERE episodeId = ?
            """,
          arguments: [replacementEpisode.id]
        )
      }
    #expect(workMode == "onDeviceReplacement")
  }

  @Test("forced replacement bypasses publisher preflight and replaces the stored source")
  func forcedReplacementBypassesPublisherAndTransitionsSource() async throws {
    let replacementText = "Fresh on-device words"
    TranscriptionHelpers.stubSpeech(
      phrases: [
        FakeSpeechTranscriptionResult(
          phrase: replacementText,
          startSeconds: 0,
          endSeconds: 60
        )
      ]
    )
    let analysisCount = ThreadSafe(0)
    Container.shared.speechAnalyzer.register {
      { _, _ in
        FakeSpeechAnalyzer(
          analyzeAudio: { _, endTime in
            analysisCount { $0 += 1 }
            return CMTime(seconds: endTime, preferredTimescale: 600)
          }
        )
      }
    }

    let transcriptURL = URL.valid("https://example.com/replacement.vtt")
    let source = PublisherTranscriptReference(
      url: transcriptURL,
      mimeType: "text/vtt",
      language: "en-US"
    )
    let episode = try await Create.podcastEpisode(
      try Create.unsavedEpisode(publisherTranscriptReferences: [source])
    )
    let originalTranscript = try await TranscriptionHelpers.storePublisherTranscript(
      for: episode.id,
      source: source
    )

    try await TranscriptionHelpers.insertForcedReplacement(episode.id)
    let queue = Container.shared.transcriptionQueue()
    await queue.waitUntilLoaded()
    #expect(queue.episodeIDs == [episode.id])
    let processor = Container.shared.transcriptionProcessor()
    processor.handleScenePhaseChange(to: .active)
    defer { processor.handleScenePhaseChange(to: .background) }

    try await Wait.until(
      { queue.episodeIDs.isEmpty },
      { "Forced replacement did not drain" }
    )

    let stored = try #require(try await Container.shared.repo().episode(episode.id))
    #expect(stored.decodedTranscript != originalTranscript)
    #expect(stored.decodedTranscript?.segments.map(\.text) == [replacementText])
    #expect(stored.publisherTranscriptSource == nil)
    #expect(analysisCount() == 1)
    let publisherSession = Container.shared.fakePublisherTranscriptSession()
    #expect(await publisherSession.requests.isEmpty)
    #expect(try await Container.shared.repo().transcriptionCheckpoint(episode.id) == nil)
  }

  @Test("failed forced replacement preserves publisher transcript and exposes retry")
  func failedReplacementPreservesPublisherTranscript() async throws {
    TranscriptionHelpers.stubSpeechFailure()
    let source = PublisherTranscriptReference(
      url: URL.valid("https://example.com/failing-replacement.vtt"),
      mimeType: "text/vtt",
      language: "en-US"
    )
    let episode = try await Create.podcastEpisode(
      try Create.unsavedEpisode(publisherTranscriptReferences: [source])
    )
    let originalTranscript = try await TranscriptionHelpers.storePublisherTranscript(
      for: episode.id,
      source: source
    )
    try await TranscriptionHelpers.insertForcedReplacement(episode.id)
    let queue = Container.shared.transcriptionQueue()
    await queue.waitUntilLoaded()
    let processor = Container.shared.transcriptionProcessor()
    processor.handleScenePhaseChange(to: .active)
    defer { processor.handleScenePhaseChange(to: .background) }

    try await Wait.until(
      { queue.status(for: episode.id, hasTranscript: true) == .failed },
      { "Failed replacement never showed as failed" }
    )

    let stored = try #require(try await Container.shared.repo().episode(episode.id))
    #expect(stored.decodedTranscript == originalTranscript)
    #expect(stored.publisherTranscriptSource == source)
    #expect(queue.failed.contains(episode.id))
  }

  @Test("pausing forced replacement preserves publisher transcript")
  func pausingReplacementPreservesPublisherTranscript() async throws {
    TranscriptionHelpers.stubSpeech(
      phrases: [
        FakeSpeechTranscriptionResult(
          phrase: "Cancelled replacement",
          startSeconds: 0,
          endSeconds: 60
        )
      ]
    )
    let analysisStarted = ThreadSafe(false)
    let analysisRelease = AsyncSemaphore(value: 0)
    Container.shared.speechAnalyzer.register {
      { _, _ in
        FakeSpeechAnalyzer(
          analyzeAudio: { _, endTime in
            analysisStarted(true)
            try await analysisRelease.waitUnlessCancelled()
            return CMTime(seconds: endTime, preferredTimescale: 600)
          }
        )
      }
    }
    let source = PublisherTranscriptReference(
      url: URL.valid("https://example.com/paused-replacement.vtt"),
      mimeType: "text/vtt",
      language: "en-US"
    )
    let episode = try await Create.podcastEpisode()
    let originalTranscript = try await TranscriptionHelpers.storePublisherTranscript(
      for: episode.id,
      source: source
    )
    try await TranscriptionHelpers.insertForcedReplacement(episode.id)
    let queue = Container.shared.transcriptionQueue()
    await queue.waitUntilLoaded()
    let processor = Container.shared.transcriptionProcessor()
    processor.handleScenePhaseChange(to: .active)
    defer {
      analysisRelease.signal()
      processor.handleScenePhaseChange(to: .background)
    }

    try await Wait.until(
      { analysisStarted() },
      { "Forced replacement never began on-device analysis" }
    )
    try await processor.pause(episode.id)
    try await Wait.until(
      {
        queue.episodeIDs.isEmpty
          && queue.interruptions[episode.id] == nil
          && queue.progress[episode.id] == nil
      },
      { "Forced replacement did not finish pausing" }
    )

    let stored = try #require(try await Container.shared.repo().episode(episode.id))
    #expect(stored.decodedTranscript == originalTranscript)
    #expect(stored.publisherTranscriptSource == source)
    #expect(!queue.failed.contains(episode.id))
  }

  @Test("publisher import cleanup preserves a replacement requested during cancellation")
  func publisherImportCleanupPreservesConcurrentReplacement() async throws {
    let replacementText = "On-device replacement wins"
    TranscriptionHelpers.stubSpeech(
      phrases: [
        FakeSpeechTranscriptionResult(
          phrase: replacementText,
          startSeconds: 0,
          endSeconds: 60
        )
      ]
    )
    let firstAnalysisStarted = AsyncSemaphore(value: 0)
    let firstAnalysisRelease = AsyncSemaphore(value: 0)
    let cancellationStarted = AsyncSemaphore(value: 0)
    let cancellationRelease = AsyncSemaphore(value: 0)
    let analyzerCreations = ThreadSafe(0)
    Container.shared.speechAnalyzer.register {
      { _, _ in
        let invocation = analyzerCreations {
          $0 += 1
          return $0
        }
        return FakeSpeechAnalyzer(
          analyzeAudio: { _, endTime in
            if invocation == 1 {
              firstAnalysisStarted.signal()
              try await firstAnalysisRelease.waitUnlessCancelled()
            }
            return CMTime(seconds: endTime, preferredTimescale: 600)
          },
          cancelAudio: {
            guard invocation == 1 else { return }
            cancellationStarted.signal()
            await cancellationRelease.wait()
          }
        )
      }
    }

    let transcriptURL = URL.valid("https://example.com/concurrent-replacement.vtt")
    let source = PublisherTranscriptReference(
      url: transcriptURL,
      mimeType: "text/vtt",
      language: "en"
    )
    let fetchCount = ThreadSafe(0)
    let publisherSession = Container.shared.fakePublisherTranscriptSession()
    await publisherSession.respond(to: transcriptURL) { url in
      let invocation = fetchCount {
        $0 += 1
        return $0
      }
      let data =
        invocation == 1
        ? Data("not WebVTT".utf8)
        : Data(
          "WEBVTT\n\n00:00:02.000 --> 00:00:04.000\nPublisher words".utf8
        )
      return (data, URL.response(url))
    }

    let episode = try await Create.podcastEpisode(
      try Create.unsavedEpisode(publisherTranscriptReferences: [source])
    )
    try await TranscriptionHelpers.insertPublisherTranscriptJob(episode.id)
    let queue = Container.shared.transcriptionQueue()
    let processor = Container.shared.transcriptionProcessor()
    let publisherProcessor = Container.shared.publisherTranscriptProcessor()
    try await queue.enqueue(episode.id)
    processor.handleScenePhaseChange(to: .active)
    defer {
      firstAnalysisRelease.signal()
      cancellationRelease.signal()
      processor.handleScenePhaseChange(to: .background)
    }

    try await firstAnalysisStarted.waitUnlessCancelled()
    let importTask = Task {
      await publisherProcessor.makeForegroundProgress()
    }
    defer { importTask.cancel() }
    try await cancellationStarted.waitUnlessCancelled()

    try await processor.enqueuePublisherReplacement(episode.id)
    #expect(queue.work(for: episode.id)?.mode == .onDeviceReplacement)
    cancellationRelease.signal()
    try await importTask.valueUnlessCancelled()

    try await Wait.until(
      {
        let stored = try await Container.shared.repo().episode(episode.id)
        return queue.episodeIDs.isEmpty
          && stored?.publisherTranscriptSource == nil
      },
      { "Concurrent replacement did not become canonical" }
    )
    let stored = try #require(try await Container.shared.repo().episode(episode.id))
    #expect(stored.decodedTranscript?.segments.map(\.text) == [replacementText])
    #expect(analyzerCreations() == 2)
    #expect(fetchCount() == 2)
  }
}
