// Copyright Justin Bishop, 2025

public import AVFoundation
import Foundation

@MainActor public protocol AVPlayable {
  var current: (any AVPlayableItem)? { get }
  func replaceCurrent(with item: (any AVPlayableItem)?)

  func play()
  func pause()
  func seek(to: CMTime)
  func seek(to: CMTime, completionHandler: @Sendable @escaping (Bool) -> Void)

  func seek(
    to: CMTime,
    toleranceBefore: CMTime,
    toleranceAfter: CMTime,
    completionHandler: @Sendable @escaping (Bool) -> Void
  )
  func cancelPendingSeeks()
  func addBoundaryTimeObserver(
    forTimes: [NSValue],
    queue: dispatch_queue_t?,
    using: @Sendable @escaping () -> Void
  ) -> Any

  func currentTime() -> CMTime
  func addPeriodicTimeObserver(
    forInterval interval: CMTime,
    queue: dispatch_queue_t?,
    using block: @Sendable @escaping (CMTime) -> Void
  ) -> Any
  func removeTimeObserver(_ observer: Any)

  var timeControlStatus: AVPlayer.TimeControlStatus { get }
  func observeTimeControlStatus(
    options: NSKeyValueObservingOptions,
    changeHandler:
      @Sendable @escaping (AVPlayer.TimeControlStatus, AVPlayer.WaitingReason?) -> Void
  ) -> NSKeyValueObservation

  var reasonForWaitingToPlay: AVPlayer.WaitingReason? { get }

  func observeRate(
    options: NSKeyValueObservingOptions,
    changeHandler: @Sendable @escaping (Float) -> Void
  ) -> NSKeyValueObservation

  var rate: Float { get }
  func setDefaultRate(_ rate: Float)
  func setRate(_ rate: Float)
}
