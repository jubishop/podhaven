// Copyright Justin Bishop, 2025

import AVFoundation
import Foundation
import Logging
import PodHavenKit

enum AudioInterruption: Sendable {
  static let notificationNames = [
    AVAudioSession.didBecomeInactiveNotification,
    AVAudioSession.resumptionRecommendationNotification,
  ]

  private static let log = Log.as(LogSubsystem.Play.audioInterruption)

  case began(reason: AVAudioSession.InterruptionReason?)
  case ended(shouldResume: Bool)

  init?(_ notification: Notification) {
    switch notification.name {
    case AVAudioSession.didBecomeInactiveNotification:
      guard
        let context = notification.userInfo?[AVAudioSession.deactivationContextKey]
          as? any AudioDeactivationContext
      else {
        Self.log.warning("Ignoring audio session deactivation without a context: \(notification)")
        return nil
      }

      switch context.source {
      case .system:
        self = .began(reason: context.interruptionReason)
      case .app:
        Self.log.debug("Ignoring audio session deactivation that PodHaven requested")
        return nil
      @unknown default:
        Self.log.warning(
          "Ignoring audio session deactivation from source: \(context.source.rawValue)"
        )
        return nil
      }
    case AVAudioSession.resumptionRecommendationNotification:
      guard
        let context = notification.userInfo?[AVAudioSession.resumptionContextKey]
          as? any AudioResumptionContext
      else {
        Self.log.warning("Ignoring resumption recommendation without a context: \(notification)")
        return nil
      }

      self = .ended(shouldResume: context.recommendation == .shouldResume)
    default:
      Self.log.warning("Ignoring notification that isn't an interruption: \(notification)")
      return nil
    }
  }
}
