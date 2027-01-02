// Copyright Justin Bishop, 2026

import AVFoundation
import Accelerate
import Foundation
public import Speech

enum SpeechAnalyzerInputError: LocalizedError {
  case incompatibleAudioFormat
  case failedToCreateBuffer

  var errorDescription: String? {
    switch self {
    case .incompatibleAudioFormat:
      "No audio format is compatible with the speech analyzer"
    case .failedToCreateBuffer:
      "An audio buffer could not be created"
    }
  }
}

public struct RangedAudioInputSequence: AsyncSequence, Sendable {
  public struct AsyncIterator: AsyncIteratorProtocol {
    let state: State

    public mutating func next() async throws -> AnalyzerInput? {
      try await state.next()
    }
  }

  private let state: State

  package init(
    file: any AudioFileReading,
    outputFormat: AVAudioFormat,
    startTime: TimeInterval,
    endTime: TimeInterval
  ) {
    state = State(
      file: file,
      outputFormat: outputFormat,
      startTime: startTime,
      endTime: endTime
    )
  }

  public func makeAsyncIterator() -> AsyncIterator {
    AsyncIterator(state: state)
  }

  actor State {
    private static let readBufferFrameCapacity: AVAudioFrameCount = 8_192
    private static let opposedCorrelation: Float = -0.5

    private let file: any AudioFileReading
    private let endFrame: AVAudioFramePosition
    private let converter: AnalyzerInputConverter
    private var pendingInputs: [AnalyzerInput] = []
    private var inputFinished = false

    init(
      file: any AudioFileReading,
      outputFormat: AVAudioFormat,
      startTime: TimeInterval,
      endTime: TimeInterval
    ) {
      self.file = file
      // Without a downmix, only the first channel reaches a mono analyzer.
      converter = AnalyzerInputConverter(analyzerFormat: outputFormat) { $0.downmix = true }

      let sampleRate = file.processingFormat.sampleRate
      let startFrame = Swift.max(
        0,
        Swift.min(
          file.length,
          AVAudioFramePosition((startTime * sampleRate).rounded(.down))
        )
      )
      endFrame = Swift.max(
        startFrame,
        Swift.min(
          file.length,
          AVAudioFramePosition((endTime * sampleRate).rounded(.up))
        )
      )
      file.framePosition = startFrame
    }

    func next() throws -> AnalyzerInput? {
      try Task.checkCancellation()

      while pendingInputs.isEmpty {
        guard !inputFinished else { return nil }

        let bufferStartFrame = file.framePosition
        let remainingFrames = endFrame - bufferStartFrame
        guard remainingFrames > 0 else {
          inputFinished = true
          pendingInputs = try converter.flush()
          continue
        }

        let frameCapacity = AVAudioFrameCount(
          Swift.min(
            AVAudioFramePosition(Self.readBufferFrameCapacity),
            remainingFrames
          )
        )
        guard
          let sourceBuffer = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat,
            frameCapacity: frameCapacity
          )
        else {
          throw SpeechAnalyzerInputError.failedToCreateBuffer
        }
        try file.read(into: sourceBuffer, frameCount: frameCapacity)
        guard sourceBuffer.frameLength > 0 else {
          inputFinished = true
          pendingInputs = try converter.flush()
          continue
        }

        // Channels with opposite polarity would cancel out in the downmix.
        if sourceBuffer.format.channelCount == 2,
          let channels = unsafe sourceBuffer.floatChannelData
        {
          let frameCount = Int(sourceBuffer.frameLength)
          let left = unsafe UnsafeMutableBufferPointer(start: channels[0], count: frameCount)
          var right = unsafe UnsafeMutableBufferPointer(start: channels[1], count: frameCount)
          let energy = unsafe (vDSP.sumOfSquares(left) * vDSP.sumOfSquares(right)).squareRoot()
          if unsafe vDSP.dot(left, right) < Self.opposedCorrelation * energy {
            unsafe vDSP.multiply(-1, right, result: &right)
          }
        }

        pendingInputs = try converter.convert(
          sourceBuffer,
          at: AVAudioTime(
            sampleTime: bufferStartFrame,
            atRate: file.processingFormat.sampleRate
          )
        )
      }
      return pendingInputs.removeFirst()
    }
  }
}
