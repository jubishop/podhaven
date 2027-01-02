// Copyright Justin Bishop, 2026

#if DEBUG
import CoreMedia
import Foundation
import PodHavenData

// Every sample episode's audio: a WAV file of silence, since the Simulator plays on the Mac.
enum SampleAudio {
  static let duration = CMTime.minutes(5)

  private static let sampleRate = 8000

  static let data: Data = {
    let silence = UInt8(128)
    let samples = Data(repeating: silence, count: sampleRate * Int(duration.seconds))

    var data = Data("RIFF".utf8)
    data.append(littleEndian: UInt32(36 + samples.count))
    data.append(contentsOf: "WAVEfmt ".utf8)
    data.append(littleEndian: UInt32(16))
    // Uncompressed, one channel, one byte a sample.
    data.append(littleEndian: UInt16(1))
    data.append(littleEndian: UInt16(1))
    data.append(littleEndian: UInt32(sampleRate))
    data.append(littleEndian: UInt32(sampleRate))
    data.append(littleEndian: UInt16(1))
    data.append(littleEndian: UInt16(8))
    data.append(contentsOf: "data".utf8)
    data.append(littleEndian: UInt32(samples.count))
    data.append(samples)
    return data
  }()
}

extension Data {
  fileprivate mutating func append<Value: FixedWidthInteger>(littleEndian value: Value) {
    for byte in 0..<(Value.bitWidth / 8) {
      append(UInt8(truncatingIfNeeded: value >> (byte * 8)))
    }
  }
}
#endif
