// Copyright Justin Bishop, 2026

import Foundation
public import PodHavenData

public struct FakeSpeechTranscriptionResult: SpeechTranscriptionResult {
  public let phrase: String
  public let startSeconds: Double?
  public let endSeconds: Double?
  public let words: [TranscriptWord]

  public init(
    phrase: String,
    startSeconds: Double?,
    endSeconds: Double? = nil,
    words: [TranscriptWord] = []
  ) {
    self.phrase = phrase
    self.startSeconds = startSeconds
    self.endSeconds = endSeconds
    self.words = words
  }
}

public enum FakeSpeechError: Error {
  case failed
}

public struct FakeSpeechTranscriber: SpeechTranscribing {
  public enum Behavior: Sendable {
    case succeed([FakeSpeechTranscriptionResult])
    case fail
  }

  private let behavior: Behavior

  public init(behavior: Behavior) {
    self.behavior = behavior
  }

  public var resultStream: AsyncThrowingStream<any SpeechTranscriptionResult, any Error> {
    AsyncThrowingStream { continuation in
      switch behavior {
      case .succeed(let results):
        for result in results { continuation.yield(result) }
        continuation.finish()
      case .fail:
        continuation.finish(throwing: FakeSpeechError.failed)
      }
    }
  }
}
