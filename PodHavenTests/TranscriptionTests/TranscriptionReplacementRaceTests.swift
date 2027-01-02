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

@testable import PodHaven

@Suite("of races with a publisher replacement's writes", .container, .timeLimit(.minutes(5)))
struct TranscriptionReplacementRaceTests {
  @Test("pause during final promotion preserves replacement progress")
  func pauseDuringFinalPromotionPreservesProgress() async throws {
    TranscriptionHelpers.stubSpeech(
      phrases: [
        FakeSpeechTranscriptionResult(
          phrase: "Completed replacement",
          startSeconds: 0,
          endSeconds: 60
        )
      ]
    )
    let source = PublisherTranscriptReference(
      url: URL.valid("https://example.com/promotion-pause.vtt"),
      mimeType: "text/vtt",
      language: "en-US"
    )
    let episode = try await CacheHelpers.createCachedEpisode(
      title: "Paused during publisher promotion",
      cachedFilename: "paused-during-publisher-promotion.mp3",
      dataSize: 1
    )
    let originalTranscript = try await TranscriptionHelpers.storePublisherTranscript(
      for: episode.id,
      source: source
    )
    try await TranscriptionHelpers.insertForcedReplacement(episode.id)
    let repo = Container.shared.repo()
    let fakeRepo = try #require(repo as? FakeRepo)
    fakeRepo.publisherReplacementHold.holdNext()
    let queue = Container.shared.transcriptionQueue()
    await queue.waitUntilLoaded()
    let processor = Container.shared.transcriptionProcessor()
    processor.handleScenePhaseChange(to: .active)
    defer {
      processor.handleScenePhaseChange(to: .background)
      fakeRepo.publisherReplacementHold.release()
    }

    try await fakeRepo.publisherReplacementHold.waitForParked()
    let checkpoint = try #require(try await repo.transcriptionCheckpoint(episode.id))

    let pauseTask = Task {
      try await processor.pause(episode.id)
    }
    // The pause owns the promotion only once it removes the queued work.
    for await episodeIDs in queue.$episodeIDs.stream() where !episodeIDs.contains(episode.id) {
      break
    }
    #expect(queue.status(for: episode.id, hasTranscript: true) == .pausing)
    fakeRepo.publisherReplacementHold.release()
    try await pauseTask.valueUnlessCancelled()

    try await Wait.until(
      {
        queue.episodeIDs.isEmpty
          && queue.interruptions[episode.id] == nil
          && queue.progress[episode.id] == nil
      },
      { "Replacement did not release promotion after pause took queue ownership" }
    )
    let stored = try #require(try await repo.episode(episode.id))
    #expect(stored.decodedTranscript == originalTranscript)
    #expect(stored.publisherTranscriptSource == source)
    #expect(try await repo.transcriptionCheckpoint(episode.id) == checkpoint)
    #expect(!queue.failed.contains(episode.id))
  }

  @Test("publisher cleanup leaves an active forced replacement running")
  func publisherCleanupLeavesActiveReplacementRunning() async throws {
    let replacementText = "Active replacement survives cleanup"
    TranscriptionHelpers.stubSpeech(
      phrases: [
        FakeSpeechTranscriptionResult(
          phrase: replacementText,
          startSeconds: 0,
          endSeconds: 60
        )
      ]
    )
    let analysisStarted = AsyncSemaphore(value: 0)
    let analysisRelease = AsyncSemaphore(value: 0)
    let cancellationCount = ThreadSafe(0)
    Container.shared.speechAnalyzer.register {
      { _, _ in
        FakeSpeechAnalyzer(
          analyzeAudio: { _, endTime in
            analysisStarted.signal()
            try await analysisRelease.waitUnlessCancelled()
            return CMTime(seconds: endTime, preferredTimescale: 600)
          },
          cancelAudio: {
            cancellationCount { $0 += 1 }
          }
        )
      }
    }

    let transcriptURL = URL.valid("https://example.com/active-replacement.vtt")
    let source = PublisherTranscriptReference(
      url: transcriptURL,
      mimeType: "text/vtt",
      language: "en"
    )
    let publisherSession = Container.shared.fakePublisherTranscriptSession()
    await publisherSession.respond(to: transcriptURL) { url in
      (
        Data(
          "WEBVTT\n\n00:00:02.000 --> 00:00:04.000\nPublisher words".utf8
        ),
        URL.response(url)
      )
    }
    let episode = try await CacheHelpers.createCachedEpisode(
      title: "Active replacement during publisher cleanup",
      cachedFilename: "active-replacement-cleanup.mp3",
      dataSize: 1,
      publisherTranscriptReferences: [source]
    )
    let repo = Container.shared.repo()
    let fakeRepo = try #require(repo as? FakeRepo)
    fakeRepo.publisherTranscriptStoreAfterWriteHold.holdNext()
    try await TranscriptionHelpers.insertPublisherTranscriptJob(episode.id)
    let queue = Container.shared.transcriptionQueue()
    let processor = Container.shared.transcriptionProcessor()
    let publisherProcessor = Container.shared.publisherTranscriptProcessor()
    try await processor.enqueuePublisherReplacement(episode.id)
    processor.handleScenePhaseChange(to: .active)
    defer {
      analysisRelease.signal()
      processor.handleScenePhaseChange(to: .background)
      fakeRepo.publisherTranscriptStoreAfterWriteHold.release()
    }

    try await analysisStarted.waitUnlessCancelled()
    let checkpoint = TranscriptionCheckpoint(
      segments: [TranscriptSegment(start: 0, end: 1, text: "Partial replacement")],
      audioTime: 1,
      duration: 60,
      locale: "en-US",
      audioSHA256: FakeAudioFileHasher.defaultSHA256
    )
    try await repo.saveTranscriptionCheckpoint(checkpoint, for: episode.id)
    let importTask = Task {
      await publisherProcessor.makeForegroundProgress()
    }
    defer { importTask.cancel() }

    try await fakeRepo.publisherTranscriptStoreAfterWriteHold.waitForParked()
    #expect(try await repo.transcriptionCheckpoint(episode.id) == checkpoint)

    fakeRepo.publisherTranscriptStoreAfterWriteHold.release()
    try await importTask.valueUnlessCancelled()
    #expect(cancellationCount() == 0)

    analysisRelease.signal()
    try await Wait.until(
      {
        let stored = try await repo.episode(episode.id)
        return queue.episodeIDs.isEmpty
          && stored?.decodedTranscript?.segments.map(\.text) == [replacementText]
          && stored?.publisherTranscriptSource == nil
      },
      { "Publisher cleanup prevented the active replacement from finishing" }
    )
  }

  @Test("final replacement promotion reconciles an overlapping queue reorder")
  func finalReplacementPromotionReconcilesOverlappingReorder() async throws {
    TranscriptionHelpers.stubSpeech(
      phrases: [
        FakeSpeechTranscriptionResult(
          phrase: "Serialized replacement",
          startSeconds: 0,
          endSeconds: 60
        )
      ]
    )
    let source = PublisherTranscriptReference(
      url: URL.valid("https://example.com/serialized-replacement.vtt"),
      mimeType: "text/vtt",
      language: "en-US"
    )
    let episode = try await CacheHelpers.createCachedEpisode(
      title: "Serialized publisher replacement",
      cachedFilename: "serialized-publisher-replacement.mp3",
      dataSize: 1
    )
    try await TranscriptionHelpers.storePublisherTranscript(for: episode.id, source: source)
    try await TranscriptionHelpers.insertForcedReplacement(episode.id)

    let reorderStoreEntered = ThreadSafe(false)
    let reorderStoreRelease = AsyncSemaphore(value: 0)
    let store = FakeTranscriptionQueueStore(
      episodeIDs: [episode.id],
      workModes: [episode.id: .onDeviceReplacement],
      beforeReorder: { _ in
        reorderStoreEntered(true)
        await reorderStoreRelease.wait()
      }
    )
    Container.shared.transcriptionQueueStore.register { store }
    Container.shared.transcriptionQueue.reset(.scope)
    Container.shared.transcriptionProcessor.reset(.scope)

    let repo = Container.shared.repo()
    let fakeRepo = try #require(repo as? FakeRepo)
    fakeRepo.publisherReplacementHold.holdNext()
    let queue = Container.shared.transcriptionQueue()
    await queue.waitUntilLoaded()
    let processor = Container.shared.transcriptionProcessor()
    processor.handleScenePhaseChange(to: .active)
    defer {
      reorderStoreRelease.signal()
      processor.handleScenePhaseChange(to: .background)
      fakeRepo.publisherReplacementHold.release()
    }

    try await fakeRepo.publisherReplacementHold.waitForParked()
    let reorderTask = Task(priority: .high) {
      try await processor.reorder([episode.id])
    }
    try await Wait.until(
      { reorderStoreEntered() },
      { "Queue reorder did not overlap final promotion" }
    )

    fakeRepo.publisherReplacementHold.release()
    reorderStoreRelease.signal()
    let reordered = try await reorderTask.valueUnlessCancelled()

    try await Wait.until(
      {
        queue.episodeIDs.isEmpty && store.removeCalls == [episode.id]
      },
      { "Final promotion did not reconcile the overlapping reorder" }
    )
    #expect(reordered)
  }

  @Test("active reorder cannot cancel committed replacement reconciliation")
  func activeReorderCannotCancelCommittedReplacementReconciliation() async throws {
    TranscriptionHelpers.stubSpeech(
      phrases: [
        FakeSpeechTranscriptionResult(
          phrase: "Completed locally",
          startSeconds: 0,
          endSeconds: 60
        )
      ]
    )
    let waitingAnalysisStarted = AsyncSemaphore(value: 0)
    let waitingAnalysisRelease = AsyncSemaphore(value: 0)
    let analyzerCreations = ThreadSafe(0)
    Container.shared.speechAnalyzer.register {
      { _, _ in
        let invocation = analyzerCreations {
          $0 += 1
          return $0
        }
        return FakeSpeechAnalyzer { _, endTime in
          if invocation == 2 {
            waitingAnalysisStarted.signal()
            try await waitingAnalysisRelease.waitUnlessCancelled()
          }
          return CMTime(seconds: endTime, preferredTimescale: 600)
        }
      }
    }

    let source = PublisherTranscriptReference(
      url: URL.valid("https://example.com/reordered-after-commit.vtt"),
      mimeType: "text/vtt",
      language: "en-US"
    )
    let replacementEpisode = try await CacheHelpers.createCachedEpisode(
      title: "Committed replacement moved from head",
      cachedFilename: "committed-replacement-moved.mp3",
      dataSize: 1
    )
    let waitingEpisode = try await CacheHelpers.createCachedEpisode(
      title: "Promoted while replacement commits",
      cachedFilename: "promoted-during-replacement.mp3",
      dataSize: 1
    )
    try await TranscriptionHelpers.storePublisherTranscript(
      for: replacementEpisode.id,
      source: source
    )
    try await TranscriptionHelpers.insertForcedReplacement(replacementEpisode.id)
    try await Container.shared.transcriptionQueue().enqueue(waitingEpisode.id)

    let reorderPersisted = AsyncSemaphore(value: 0)
    let reorderReturnRelease = AsyncSemaphore(value: 0)
    let store = FakeTranscriptionQueueStore(
      episodeIDs: [replacementEpisode.id, waitingEpisode.id],
      workModes: [replacementEpisode.id: .onDeviceReplacement],
      afterReorder: { _ in
        reorderPersisted.signal()
        await reorderReturnRelease.wait()
      }
    )
    Container.shared.transcriptionQueueStore.register { store }
    Container.shared.transcriptionQueue.reset(.scope)
    Container.shared.transcriptionProcessor.reset(.scope)

    let repo = Container.shared.repo()
    let fakeRepo = try #require(repo as? FakeRepo)
    fakeRepo.publisherReplacementHold.holdNext()
    fakeRepo.publisherReplacementAfterWriteHold.holdNext()
    let queue = Container.shared.transcriptionQueue()
    await queue.waitUntilLoaded()
    let processor = Container.shared.transcriptionProcessor()
    processor.handleScenePhaseChange(to: .active)
    defer {
      reorderReturnRelease.signal()
      waitingAnalysisRelease.signal()
      processor.handleScenePhaseChange(to: .background)
      fakeRepo.publisherReplacementHold.release()
      fakeRepo.publisherReplacementAfterWriteHold.release()
    }

    try await fakeRepo.publisherReplacementHold.waitForParked()
    let reorderTask = Task {
      try await processor.reorder([
        waitingEpisode.id,
        replacementEpisode.id,
      ])
    }
    try await reorderPersisted.waitUnlessCancelled()

    fakeRepo.publisherReplacementHold.release()
    try await fakeRepo.publisherReplacementAfterWriteHold.waitForParked()
    reorderReturnRelease.signal()
    #expect(try await reorderTask.valueUnlessCancelled())
    fakeRepo.publisherReplacementAfterWriteHold.release()
    try await waitingAnalysisStarted.waitUnlessCancelled()

    #expect(queue.episodeIDs == [waitingEpisode.id])
    #expect(
      try await store.fetchAll().map(\.episodeID) == [waitingEpisode.id]
    )
    let stored = try #require(
      try await repo.episode(replacementEpisode.id)
    )
    #expect(stored.publisherTranscriptSource == nil)

    waitingAnalysisRelease.signal()
    try await Wait.until(
      { queue.episodeIDs.isEmpty },
      { "Queue did not finish after replacement reconciliation" }
    )
  }
}
