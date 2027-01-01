// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import PodHavenKitTesting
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

  @Test(
    "a stereo file's channels mix into the analyzer's one channel without cancelling",
    arguments: [
      (channelLevels: [0.5, 0], monoLevel: 0.25),
      (channelLevels: [0, 0.5], monoLevel: 0.25),
      (channelLevels: [0.5, 0.5], monoLevel: 0.5),
      (channelLevels: [0.95, 0.95], monoLevel: 0.95),
      (channelLevels: [0.5, -0.5], monoLevel: 0.5),
    ] as [(channelLevels: [Float], monoLevel: Double)]
  )
  func mixesStereoChannels(channelLevels: [Float], monoLevel: Double) async throws {
    let outputFormat = try analyzerFormat()
    let audioFileProvider = Container.shared.fakeAudioFileProvider()
    audioFileProvider.setDuration(3)
    audioFileProvider.setFormat(sampleRate: 44_100, channelCount: 2)
    audioFileProvider.setChannelLevels(channelLevels)
    let inputSequence = RangedAudioInputSequence(
      file: try audioFileProvider.audioFile(
        forReading: URL(filePath: "/episode.mp3")
      ),
      outputFormat: outputFormat,
      startTime: 0,
      endTime: 3
    )

    var samples: [Int16] = []
    for try await input in inputSequence { samples += try monoSamples(of: input) }

    // The resampler rings where the sound starts and ends.
    let steadySamples = samples.dropFirst(1_000).dropLast(1_000)
    #expect(steadySamples.count > 40_000)
    let expectedSample = monoLevel * Double(Int16.max)
    #expect(steadySamples.allSatisfy { abs(Double($0) - expectedSample) < 10 })
  }

  // AnalyzerInput deprecates its buffer and offers no other access to its
  // samples, so this finds the converted bytes by reflection.
  private func monoSamples(of input: AnalyzerInput) throws -> [Int16] {
    let frameCount = Int(
      (input.bufferDuration.seconds * input.bufferFormat.sampleRate).rounded()
    )
    let bytes = try #require(
      Self.firstData(in: input, byteCount: frameCount * MemoryLayout<Int16>.size),
      "AnalyzerInput no longer stores its samples as Data"
    )
    return unsafe bytes.withUnsafeBytes { unsafe Array($0.bindMemory(to: Int16.self)) }
  }

  private static func firstData(in value: Any, byteCount: Int) -> Data? {
    if let data = value as? Data { return data.count == byteCount ? data : nil }
    for child in Mirror(reflecting: value).children {
      if let data = firstData(in: child.value, byteCount: byteCount) { return data }
    }
    return nil
  }

  private func analyzerFormat() throws -> AVAudioFormat {
    try #require(
      AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: 16_000,
        channels: 1,
        interleaved: true
      )
    )
  }

  private func expectInputs(
    from source: Source,
    startTime: TimeInterval,
    endTime: TimeInterval,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let outputFormat = try analyzerFormat()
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
