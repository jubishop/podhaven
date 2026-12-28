// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Speech
import Testing

@testable import PodHaven

@Suite("of RangedAudioInputSequence", .container)
struct RangedAudioInputSequenceTests {
  struct Source: Sendable {
    let sampleRate: Double
    let channelCount: AVAudioChannelCount
  }

  private static let sources = [
    Source(sampleRate: 16_000, channelCount: 1),
    Source(sampleRate: 22_050, channelCount: 1),
    Source(sampleRate: 44_100, channelCount: 2),
    Source(sampleRate: 48_000, channelCount: 2),
  ]

  @Test("converts a whole file to the analyzer's format", arguments: sources)
  func convertsWholeFile(_ source: Source) async throws {
    try await expectInputs(from: source, startTime: 0, endTime: 30)
  }

  @Test("a resumed range keeps its times in the episode", arguments: sources)
  func resumedRangeKeepsEpisodeTimes(_ source: Source) async throws {
    try await expectInputs(from: source, startTime: 12.5, endTime: 25.25)
  }

  @Test("the final flush delivers a range shorter than one buffer", arguments: sources)
  func finalFlushDeliversShortRange(_ source: Source) async throws {
    try await expectInputs(from: source, startTime: 12.5, endTime: 12.51)
  }

  private func expectInputs(
    from source: Source,
    startTime: TimeInterval,
    endTime: TimeInterval,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let outputFormat = try #require(
      AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: 16_000,
        channels: 1,
        interleaved: true
      )
    )
    let audioFileProvider = Container.shared.fakeAudioFileProvider()
    audioFileProvider.setDuration(30)
    audioFileProvider.setFormat(
      sampleRate: source.sampleRate,
      channelCount: source.channelCount
    )
    let inputSequence = RangedAudioInputSequence(
      file: try audioFileProvider.audioFile(
        forReading: URL(filePath: "/episode.mp3")
      ),
      outputFormat: outputFormat,
      startTime: startTime,
      endTime: endTime
    )

    var inputs: [AnalyzerInput] = []
    for try await input in inputSequence { inputs.append(input) }

    let outputFrameDuration = 1 / outputFormat.sampleRate
    #expect(
      inputs.allSatisfy { $0.bufferFormat == outputFormat },
      sourceLocation: sourceLocation
    )
    let firstInput = try #require(inputs.first, sourceLocation: sourceLocation)
    #expect(firstInput.bufferStartTime?.seconds == startTime, sourceLocation: sourceLocation)
    var convertedThrough = startTime
    for input in inputs {
      let inputStartTime = input.bufferStartTime?.seconds ?? convertedThrough
      #expect(
        abs(inputStartTime - convertedThrough) < outputFrameDuration,
        sourceLocation: sourceLocation
      )
      convertedThrough = inputStartTime + input.bufferDuration.seconds
    }
    // The range's end rounds up to a source frame, then to an output frame.
    #expect(
      abs(convertedThrough - endTime) < outputFrameDuration + 1 / source.sampleRate,
      sourceLocation: sourceLocation
    )
  }
}
