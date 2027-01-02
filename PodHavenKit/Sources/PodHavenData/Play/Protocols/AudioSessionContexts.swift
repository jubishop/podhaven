// Copyright Justin Bishop, 2026

// Only the system can create the audio session's own contexts, so tests stand in for them here.
public protocol AudioDeactivationContext: Sendable {
  var deactivationSource: AudioSession.DeactivationSource { get }
  var interruptionReason: AudioSession.InterruptionReason? { get }
}

public protocol AudioResumptionContext: Sendable {
  var shouldResume: Bool { get }
}
