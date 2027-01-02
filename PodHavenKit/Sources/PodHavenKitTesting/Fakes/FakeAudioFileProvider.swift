// Copyright Justin Bishop, 2026

package import AVFoundation
package import FactoryKit
package import Foundation
package import PodHavenData
import PodHavenKit

extension Container {
  package var fakeAudioFileProvider: Factory<FakeAudioFileProvider> {
    Factory(self) { FakeAudioFileProvider() }.scope(.cached)
  }
}

private enum FakeAudioFileError: Error {
  case failedToCreateFormat
}

package final class FakeAudioFileProvider: AudioFileProviding, Sendable {
  private struct Configuration: Sendable {
    var durationSeconds: TimeInterval = 60
    var sampleRate = 44_100.0
    var channelCount: AVAudioChannelCount = 1
    var channelLevels: [Float] = []
  }

  private let configuration = ThreadSafe(Configuration())

  package func setDuration(_ durationSeconds: TimeInterval) {
    configuration { $0.durationSeconds = durationSeconds }
  }

  package func setFormat(sampleRate: Double, channelCount: AVAudioChannelCount) {
    configuration {
      $0.sampleRate = sampleRate
      $0.channelCount = channelCount
    }
  }

  // Channels without a level are silent.
  package func setChannelLevels(_ channelLevels: [Float]) {
    configuration { $0.channelLevels = channelLevels }
  }

  package func audioFile(forReading url: URL) throws -> any AudioFileReading {
    let configuration = configuration()
    guard
      let format = AVAudioFormat(
        standardFormatWithSampleRate: configuration.sampleRate,
        channels: configuration.channelCount
      )
    else {
      throw FakeAudioFileError.failedToCreateFormat
    }
    return FakeAudioFile(
      format: format,
      length: AVAudioFramePosition(
        (configuration.durationSeconds * configuration.sampleRate).rounded()
      ),
      channelLevels: configuration.channelLevels
    )
  }
}

private final class FakeAudioFile: AudioFileReading, Sendable {
  let length: AVAudioFramePosition
  let processingFormat: AVAudioFormat

  private let channelLevels: [Float]
  private let position = ThreadSafe<AVAudioFramePosition>(0)

  var framePosition: AVAudioFramePosition {
    get { position() }
    set { position(newValue) }
  }

  init(format: AVAudioFormat, length: AVAudioFramePosition, channelLevels: [Float]) {
    processingFormat = format
    self.length = length
    self.channelLevels = channelLevels
  }

  func read(
    into buffer: AVAudioPCMBuffer,
    frameCount: AVAudioFrameCount
  ) throws {
    let framesRead = position { position in
      let availableFrames = Swift.max(0, length - position)
      let framesRead = AVAudioFrameCount(
        Swift.min(AVAudioFramePosition(frameCount), availableFrames)
      )
      position += AVAudioFramePosition(framesRead)
      return framesRead
    }
    buffer.frameLength = framesRead
    if let channelData = unsafe buffer.floatChannelData {
      for channel in 0..<Int(buffer.format.channelCount) {
        let level = channel < channelLevels.count ? channelLevels[channel] : 0
        unsafe channelData[channel].update(repeating: level, count: Int(framesRead))
      }
    }
  }
}
