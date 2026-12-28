// Copyright Justin Bishop, 2026

import AVFoundation

@testable import PodHaven

struct FakeAudioDeactivationContext: AudioDeactivationContext {
  let source: AVAudioSession.DeactivationSource
  var interruptionReason: AVAudioSession.InterruptionReason? {
    source == .system ? .default : nil
  }
}

struct FakeAudioResumptionContext: AudioResumptionContext {
  let recommendation: AVAudioSession.ResumptionRecommendation
}
