// Copyright Justin Bishop, 2025

public import FactoryKit
import Foundation
import PodHavenKit

#if os(iOS)
public import AVFoundation
#endif

extension Container {
  public var audioSession: Factory<any AudioSessioning> {
    Factory(self) {
      #if os(iOS)
      SystemAudioSession()
      #else
      Assert.fatal("Only iOS has an audio session")
      #endif
    }
  }
}

extension AudioSession {
  #if os(iOS)
  static let didBecomeInactiveNotification = AVAudioSession.didBecomeInactiveNotification
  static let deactivationContextKey = AVAudioSession.deactivationContextKey
  static let resumptionRecommendationNotification =
    AVAudioSession.resumptionRecommendationNotification
  static let resumptionContextKey = AVAudioSession.resumptionContextKey
  #else
  // macOS posts neither, so these stand for them only in tests.
  static let didBecomeInactiveNotification = Notification.Name("didBecomeInactive")
  static let deactivationContextKey = "deactivationContext"
  static let resumptionRecommendationNotification = Notification.Name("resumptionRecommendation")
  static let resumptionContextKey = "resumptionContext"
  #endif
}

#if os(iOS)
private struct SystemAudioSession: AudioSessioning {
  private var session: AVAudioSession { AVAudioSession.sharedInstance() }

  var category: AudioSession.Category { .init(rawValue: session.category.rawValue) }
  var mode: AudioSession.Mode { .init(rawValue: session.mode.rawValue) }
  var routeSharingPolicy: AudioSession.RouteSharingPolicy {
    .init(rawValue: session.routeSharingPolicy.rawValue)
  }
  var isOtherAudioPlaying: Bool { session.isOtherAudioPlaying }
  var currentRouteOutputs: [AudioSession.Port] {
    session.currentRoute.outputs.map { .init(rawValue: $0.portType.rawValue) }
  }

  func setCategory(
    _ category: AudioSession.Category,
    mode: AudioSession.Mode,
    policy: AudioSession.RouteSharingPolicy
  ) throws {
    guard let policy = AVAudioSession.RouteSharingPolicy(rawValue: policy.rawValue)
    else { Assert.fatal("AVAudioSession has no route sharing policy \(policy.rawValue)") }
    try session.setCategory(
      .init(rawValue: category.rawValue),
      mode: .init(rawValue: mode.rawValue),
      policy: policy,
      options: []
    )
  }

  func setMode(_ mode: AudioSession.Mode) throws {
    try session.setMode(.init(rawValue: mode.rawValue))
  }

  func setActive(_ active: Bool, options: AudioSession.SetActiveOptions) throws {
    try session.setActive(active, options: .init(rawValue: options.rawValue))
  }
}

extension AVAudioSession.DeactivationContext: AudioDeactivationContext {
  public var deactivationSource: AudioSession.DeactivationSource {
    .init(rawValue: source.rawValue)
  }
  public var interruptionReason: AudioSession.InterruptionReason? {
    guard let interruptionContext else { return nil }
    return .init(rawValue: interruptionContext.reason.rawValue)
  }
}

extension AVAudioSession.ResumptionContext: AudioResumptionContext {
  public var shouldResume: Bool { recommendation == .shouldResume }
}
#endif
