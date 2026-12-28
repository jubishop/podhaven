// Copyright Justin Bishop, 2026

import AVFoundation

// Only the system can create the audio session's own contexts, so tests stand in for them here.
protocol AudioDeactivationContext: Sendable {
  var source: AVAudioSession.DeactivationSource { get }
  var interruptionReason: AVAudioSession.InterruptionReason? { get }
}

protocol AudioResumptionContext: Sendable {
  var recommendation: AVAudioSession.ResumptionRecommendation { get }
}

extension AVAudioSession.DeactivationContext: AudioDeactivationContext {
  var interruptionReason: AVAudioSession.InterruptionReason? { interruptionContext?.reason }
}

extension AVAudioSession.ResumptionContext: AudioResumptionContext {}
