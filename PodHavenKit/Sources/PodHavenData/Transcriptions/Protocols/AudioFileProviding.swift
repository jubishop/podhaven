// Copyright Justin Bishop, 2026

package import AVFoundation
package import Foundation

package protocol AudioFileReading: AnyObject, Sendable {
  var length: AVAudioFramePosition { get }
  var processingFormat: AVAudioFormat { get }
  var framePosition: AVAudioFramePosition { get set }

  func read(
    into buffer: AVAudioPCMBuffer,
    frameCount: AVAudioFrameCount
  ) throws
}

extension AVAudioFile: AudioFileReading {}

package protocol AudioFileProviding: Sendable {
  func audioFile(forReading url: URL) throws -> any AudioFileReading
}
