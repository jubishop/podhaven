// Copyright Justin Bishop, 2026

public import PodHavenData

public struct FakeAudioDeactivationContext: AudioDeactivationContext {
  public let deactivationSource: AudioSession.DeactivationSource
  public var interruptionReason: AudioSession.InterruptionReason? {
    deactivationSource == .system ? .init(rawValue: 0) : nil
  }

  public init(source: AudioSession.DeactivationSource) {
    deactivationSource = source
  }
}

public struct FakeAudioResumptionContext: AudioResumptionContext {
  public let shouldResume: Bool

  public init(shouldResume: Bool) {
    self.shouldResume = shouldResume
  }
}
