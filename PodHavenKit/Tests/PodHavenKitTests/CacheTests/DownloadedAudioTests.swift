// Copyright Justin Bishop, 2027

import AVFoundation
import FactoryKit
import PodHavenData
import PodHavenKitTesting
import Testing

@Suite("of what the cache checks in a downloaded file", .container)
struct DownloadedAudioTests {
  @Test("an audio file is playable and has its duration")
  func audioFileIsPlayable() async throws {
    let url = TestFiles.uniqueURL().appendingPathExtension("wav")
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
    buffer.frameLength = 16_000
    do {
      let file = try AVAudioFile(forWriting: url, settings: format.settings)
      try file.write(from: buffer)
    }

    let audio = try await DownloadedAudio.load(from: url)

    #expect(audio.isPlayable)
    #expect(audio.duration == CMTime(value: 16_000, timescale: 8_000))
  }

  @Test(
    "a duration that tells nothing is unknown",
    arguments: [CMTime.zero, .indefinite, .invalid]
  )
  func uselessDurationIsUnknown(duration: CMTime) {
    #expect(DownloadedAudio(isPlayable: true, duration: duration).duration == nil)
  }
}
