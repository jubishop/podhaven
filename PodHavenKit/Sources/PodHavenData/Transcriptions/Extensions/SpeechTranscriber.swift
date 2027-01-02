// Copyright Justin Bishop, 2026

public import FactoryKit
public import Foundation
public import Speech

// MARK: - Container

extension Container {
  // Builds the transcription module for a locale, returning the protocol so the
  // concrete SpeechTranscriber stays behind the test seam.
  public var speechTranscriber: Factory<@Sendable (Locale) -> any SpeechTranscribing> {
    Factory(self) {
      { locale in
        SpeechTranscriber(
          locale: locale,
          transcriptionOptions: [],
          reportingOptions: [],
          attributeOptions: [.audioTimeRange]
        )
      }
    }
  }
}

// MARK: - SpeechTranscriber.Result Conformance

extension SpeechTranscriber.Result: SpeechTranscriptionResult {
  public var phrase: String { String(text.characters) }
  public var words: [TranscriptWord] {
    text.runs.compactMap { run in
      guard let audioTimeRange = run.audioTimeRange else { return nil }
      return TranscriptWord(
        start: audioTimeRange.start.seconds,
        end: audioTimeRange.end.seconds,
        text: String(text[run.range].characters)
      )
    }
  }
  public var startSeconds: Double? {
    text.runs.compactMap { $0.audioTimeRange?.start.seconds }.min()
  }
  public var endSeconds: Double? {
    text.runs.compactMap { $0.audioTimeRange?.end.seconds }.max()
  }
}

// MARK: - SpeechTranscriber Conformance

extension SpeechTranscriber: SpeechTranscribing {
  // Bridges the module's single-consumer AsyncSequence into a Sendable stream
  // of the abstracted result type.
  public var resultStream: AsyncThrowingStream<any SpeechTranscriptionResult, any Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          for try await result in results {
            continuation.yield(result)
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}
