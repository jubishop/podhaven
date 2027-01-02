// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
public import PodHavenData
import PodHavenKit
public import Tagged
import Testing

public enum TranscriptionHelpers {
  @MainActor
  public static func waitForQueuedEpisode(
    _ episodeID: Episode.ID,
    in queue: TranscriptionQueue
  ) async -> [Episode.ID] {
    for await episodeIDs in queue.$episodeIDs.stream()
    where episodeIDs.contains(episodeID) {
      return episodeIDs
    }
    return queue.episodeIDs
  }

  // Registers the on-device speech seam so transcription proceeds in tests: a
  // no-op analyzer, a supported+installed locale, and a transcriber emitting the
  // given phrases. Returns the model manager so callers can assert on installs.
  @discardableResult
  public static func stubSpeech(
    phrases: [FakeSpeechTranscriptionResult] = [],
    durationSeconds: Double = 60,
    modelManager: FakeSpeechModelManager = FakeSpeechModelManager()
  ) -> FakeSpeechModelManager {
    Container.shared.fakeAudioFileProvider().setDuration(durationSeconds)
    Container.shared.speechTranscriber.register {
      { _ in FakeSpeechTranscriber(behavior: .succeed(phrases)) }
    }
    Container.shared.speechAnalyzer.register {
      { _, _ in FakeSpeechAnalyzer() }
    }
    Container.shared.speechModelManager.register { modelManager }
    return modelManager
  }

  public static func stubSpeechFailure() {
    Container.shared.speechTranscriber.register { { _ in FakeSpeechTranscriber(behavior: .fail) } }
    Container.shared.speechAnalyzer.register { { _, _ in FakeSpeechAnalyzer() } }
    Container.shared.speechModelManager.register { FakeSpeechModelManager() }
  }

  public static func prepareAvailability(
    modelManager: FakeSpeechModelManager = FakeSpeechModelManager()
  ) async {
    Container.shared.speechModelManager.register { modelManager }
    await Container.shared.transcriptionAvailability().prepare()
  }

  // MARK: - Publisher transcripts

  public static func insertPublisherTranscriptJob(_ episodeID: Episode.ID) async throws {
    let nextAttemptAt = Container.shared.dateProvider().now
    try await Container.shared.appDB().writer
      .write { db in
        try PublisherTranscriptImportStore.insert(
          episodeID,
          nextAttemptAt: nextAttemptAt,
          in: db
        )
      }
  }

  // Queues a replacement in the database, as an earlier launch left it, for a queue yet to load.
  public static func insertForcedReplacement(_ episodeID: Episode.ID) async throws {
    try await Container.shared.appDB().unsafeTestDB
      .write { db in
        try db.execute(
          sql: """
            INSERT INTO episodeTranscriptionQueue (episodeId, workMode)
            VALUES (?, 'onDeviceReplacement')
            """,
          arguments: [episodeID]
        )
      }
    Container.shared.transcriptionQueue.reset(.scope)
    Container.shared.transcriptionProcessor.reset(.scope)
  }

  @discardableResult
  public static func storePublisherTranscript(
    for episodeID: Episode.ID,
    source: PublisherTranscriptReference,
    text: String = "Publisher words"
  ) async throws -> Transcript {
    let transcript = Transcript(
      segments: [TranscriptSegment(start: 0, end: 1, text: text)],
      locale: "en-US",
      createdAt: Date(timeIntervalSince1970: 0)
    )
    #expect(
      try await Container.shared.repo()
        .storeTranscriptIfAbsent(
          episodeID,
          transcript: transcript,
          publisherSource: source
        )
    )
    return transcript
  }
}
