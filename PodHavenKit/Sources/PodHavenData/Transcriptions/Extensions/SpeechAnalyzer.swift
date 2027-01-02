// Copyright Justin Bishop, 2026

public import FactoryKit
import PodHavenKit
public import Speech

// MARK: - Container

extension Container {
  // Builds the analyzer for a module. Like AVPlayer.replaceCurrent's downcast,
  // it recovers the concrete SpeechTranscriber the analyzer requires from the
  // abstracted transcriber.
  public var speechAnalyzer:
    Factory<@Sendable (any SpeechTranscribing, SpeechAnalyzer.Options?) -> any SpeechAnalyzing>
  {
    Factory(self) {
      { transcribing, options in
        guard let module = transcribing as? SpeechTranscriber
        else {
          Assert.fatal("speechAnalyzer requires a real SpeechTranscriber module: \(transcribing)")
        }
        return SpeechAnalyzer(modules: [module], options: options)
      }
    }
  }
}

// MARK: - SpeechAnalyzer Conformance

extension SpeechAnalyzer: SpeechAnalyzing {
  public func bestAvailableAudioFormat(
    considering inputFormat: AVAudioFormat
  ) async -> AVAudioFormat? {
    await SpeechAnalyzer.bestAvailableAudioFormat(
      compatibleWith: modules,
      considering: inputFormat
    )
  }

  public func analyze(_ inputSequence: RangedAudioInputSequence) async throws -> CMTime? {
    try await analyzeSequence(inputSequence)
  }

  public func finalize(through time: CMTime) async throws {
    try await finalizeAndFinish(through: time)
  }

  public func cancel() async {
    await cancelAndFinishNow()
  }
}
