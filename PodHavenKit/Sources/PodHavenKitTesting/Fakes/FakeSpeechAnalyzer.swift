// Copyright Justin Bishop, 2026

public import AVFoundation
public import CoreMedia
public import Foundation
public import PodHavenData
public import Speech

public struct FakeSpeechAnalyzer: SpeechAnalyzing {
  public typealias AnalyzeAudio =
    @Sendable (_ startTime: TimeInterval, _ endTime: TimeInterval) async throws -> CMTime?

  private let analyzeAudio: AnalyzeAudio?
  private let cancelAudio: (@Sendable () async -> Void)?
  private let outputFormat: AVAudioFormat?
  private let consumeInput: (@Sendable (AnalyzerInput) async throws -> Void)?

  public init(
    analyzeAudio: AnalyzeAudio? = nil,
    cancelAudio: (@Sendable () async -> Void)? = nil,
    outputFormat: AVAudioFormat? = nil,
    consumeInput: (@Sendable (AnalyzerInput) async throws -> Void)? = nil
  ) {
    self.analyzeAudio = analyzeAudio
    self.cancelAudio = cancelAudio
    self.outputFormat = outputFormat
    self.consumeInput = consumeInput
  }

  public func bestAvailableAudioFormat(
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

  public func analyze(_ inputSequence: RangedAudioInputSequence) async throws -> CMTime? {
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

  public func finalize(through time: CMTime) async throws {}

  public func cancel() async {
    if let cancelAudio { await cancelAudio() }
  }
}
