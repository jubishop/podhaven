// Copyright Justin Bishop, 2026

import AVFoundation
import Foundation
import Speech

@testable import PodHaven

struct FakeSpeechAnalyzer: SpeechAnalyzing {
  var analyzeAudio:
    (@Sendable (_ startTime: TimeInterval, _ endTime: TimeInterval) async throws -> CMTime?)?
  var cancelAudio: (@Sendable () async -> Void)?
  var outputFormat: AVAudioFormat?
  var consumeInput: (@Sendable (AnalyzerInput) async throws -> Void)?

  func bestAvailableAudioFormat(
    considering inputFormat: AVAudioFormat
  ) async -> AVAudioFormat? {
    // AnalyzerInput traps on samples that aren't 16-bit integers.
    outputFormat
      ?? AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: inputFormat.sampleRate,
        channels: 1,
        interleaved: true
      )
  }

  func analyze(_ inputSequence: RangedAudioInputSequence) async throws -> CMTime? {
    var startTime: CMTime?
    var analyzedThrough = CMTime.zero
    for try await input in inputSequence {
      if let consumeInput {
        try await consumeInput(input)
      }
      let inputStartTime = input.bufferStartTime ?? analyzedThrough
      if startTime == nil { startTime = inputStartTime }
      analyzedThrough = inputStartTime + input.bufferDuration
    }
    guard let startTime else { return nil }
    if let analyzeAudio {
      return try await analyzeAudio(startTime.seconds, analyzedThrough.seconds)
    }
    return analyzedThrough
  }

  func finalize(through time: CMTime) async throws {}

  func cancel() async {
    if let cancelAudio { await cancelAudio() }
  }
}
