// Copyright Justin Bishop, 2025

public import Foundation
import Logging
import PodHavenKit

public enum AudioInterruption: Sendable {
  public static let notificationNames = [
    AudioSession.didBecomeInactiveNotification,
    AudioSession.resumptionRecommendationNotification,
  ]

  private static let log = Log.as(LogSubsystem.Play.audioInterruption)

  case began(reason: AudioSession.InterruptionReason?)
  case ended(shouldResume: Bool)

  public init?(_ notification: Notification) {
    switch notification.name {
    case AudioSession.didBecomeInactiveNotification:
      guard
        let context = notification.userInfo?[AudioSession.deactivationContextKey]
          as? any AudioDeactivationContext
      else {
        Self.log.warning("Ignoring audio session deactivation without a context: \(notification)")
        return nil
      }

      switch context.deactivationSource {
      case .system:
        self = .began(reason: context.interruptionReason)
      case .app:
        Self.log.debug("Ignoring audio session deactivation that PodHaven requested")
        return nil
      default:
        Self.log.warning(
          "Ignoring audio session deactivation from source: \(context.deactivationSource.rawValue)"
        )
        return nil
      }
    case AudioSession.resumptionRecommendationNotification:
      guard
        let context = notification.userInfo?[AudioSession.resumptionContextKey]
          as? any AudioResumptionContext
      else {
        Self.log.warning("Ignoring resumption recommendation without a context: \(notification)")
        return nil
      }

      self = .ended(shouldResume: context.shouldResume)
    default:
      Self.log.warning("Ignoring notification that isn't an interruption: \(notification)")
      return nil
    }
  }
}
