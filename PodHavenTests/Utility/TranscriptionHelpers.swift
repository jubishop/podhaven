// Copyright Justin Bishop, 2026

import FactoryKit
import PodHavenData

@testable import PodHaven

enum TranscriptionHelpers {
  @MainActor
  static func waitForQueuedEpisode(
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
  static func stubSpeech(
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

  static func stubSpeechFailure() {
    Container.shared.speechTranscriber.register { { _ in FakeSpeechTranscriber(behavior: .fail) } }
    Container.shared.speechAnalyzer.register { { _, _ in FakeSpeechAnalyzer() } }
    Container.shared.speechModelManager.register { FakeSpeechModelManager() }
  }

  static func prepareAvailability(
    modelManager: FakeSpeechModelManager = FakeSpeechModelManager()
  ) async {
    Container.shared.speechModelManager.register { modelManager }
    await Container.shared.transcriptionAvailability().prepare()
  }
}
