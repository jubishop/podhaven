// Copyright Justin Bishop, 2025

public import AVFoundation
public import FactoryKit
public import Foundation
import Logging
public import PodHavenData
import PodHavenKit

extension Container {
  // Production makes another player after a media services reset, so this finds the current one
  // rather than keep its own.
  @MainActor public var fakeAVPlayer: Factory<FakeAVPlayer> {
    Factory(self) {
      guard let player = self.avPlayer() as? FakeAVPlayer
      else { Assert.fatal("avPlayer isn't a FakeAVPlayer") }
      return player
    }
  }
}

@MainActor
public class FakeAVPlayer: AVPlayable, Identifiable, Equatable {
  public let id = UUID()
  public nonisolated static func == (lhs: FakeAVPlayer, rhs: FakeAVPlayer) -> Bool {
    lhs.id == rhs.id
  }

  @DynamicInjected(\.notifier) private var notifier

  private static let log = Log.as(LogSubsystem.Play.avPlayer)

  // MARK: - Helper Classes

  public struct TimeObserver: Sendable {
    let interval: CMTime
    let queue: dispatch_queue_t?
    public let block: @Sendable (CMTime) -> Void
  }

  public struct ObservationHandler<Handler: Sendable>: Sendable {
    weak var observation: NSKeyValueObservation?
    public let handler: Handler
  }

  // MARK: - State Management

  public var seekHandler: (CMTime) async -> Bool = { _ in (true) }
  public var resetTimeOnReplacement = false
  public private(set) var seekRequests: [CMTime] = []
  public private(set) var preciseSeekRequests: [(CMTime, CMTime, CMTime)] = []
  private var seekGeneration = UUID()
  public private(set) var completedSeekCount = 0
  public var boundaryObservers: [UUID: @Sendable () -> Void] = [:]

  public func cancelPendingSeeks() { seekGeneration = UUID() }

  public func seek(
    to time: CMTime,
    toleranceBefore: CMTime,
    toleranceAfter: CMTime,
    completionHandler: @escaping @Sendable (Bool) -> Void
  ) {
    preciseSeekRequests.append((time, toleranceBefore, toleranceAfter))
    seek(to: time, completionHandler: completionHandler)
  }

  public func addBoundaryTimeObserver(
    forTimes: [NSValue],
    queue: dispatch_queue_t?,
    using block: @escaping @Sendable () -> Void
  ) -> Any {
    let id = UUID()
    boundaryObservers[id] = block
    return id
  }
  public var rateObservations: [ObservationHandler<@Sendable (Float) -> Void>] = []
  public typealias StatusHandler =
    @Sendable (AVPlayer.TimeControlStatus, AVPlayer.WaitingReason?) -> Void
  public var statusObservations: [ObservationHandler<StatusHandler>] = []
  public var timeObservers: [UUID: TimeObserver] = [:]
  public var currentTimeValue: CMTime = .zero {
    didSet {
      let currentTimeValue = currentTimeValue
      for observer in timeObservers.values {
        if let queue = observer.queue {
          queue.async {
            observer.block(currentTimeValue)
          }
        } else {
          observer.block(currentTimeValue)
        }
      }
    }
  }

  // MARK: - AVPlayable Current

  public private(set) var current: (any AVPlayableItem)? {
    didSet {
      Self.log.debug("didSet current to: \(String(describing: current))")

      // AVPlayer keeps its rate without an item, waiting for one to play.
      if current == nil {
        if timeControlStatus != .paused { waitingToPlay(waitingReason: .noItemToPlay) }
      } else if timeControlStatus == .waitingToPlayAtSpecifiedRate {
        timeControlStatus = .playing
        setRate(defaultRate)
      }
      // else: (paused stays paused, playing stays playing if replacing items)
    }
  }

  // Runs once, as the item is next cleared.
  public var beforeNextClear: (() -> Void)?

  public func replaceCurrent(with item: (any AVPlayableItem)?) {
    if item == nil, let beforeNextClear {
      self.beforeNextClear = nil
      beforeNextClear()
    }
    current = item
    if resetTimeOnReplacement { currentTimeValue = .zero }
  }

  // MARK: - AVPlayable Playback

  public private(set) var playCallCount = 0
  public private(set) var pauseCallCount = 0
  private var queuedPlayStatuses: [AVPlayer.TimeControlStatus] = []
  // Runs once, inside the next `play()`.
  public var beforeNextPlay: (() -> Void)?

  public func play() {
    playCallCount += 1
    if let beforeNextPlay {
      self.beforeNextPlay = nil
      beforeNextPlay()
    }
    if let queuedStatus = queuedPlayStatuses.first {
      queuedPlayStatuses.removeFirst()
      timeControlStatus = queuedStatus
      if queuedStatus == .playing {
        setRate(defaultRate)
      } else if queuedStatus == .paused {
        setRate(0.0)
      }
      return
    }

    if current == nil {
      setRate(defaultRate)
      waitingToPlay(waitingReason: .noItemToPlay)
    } else {
      // AVPlayer reports no status change when play() finds it already playing.
      if timeControlStatus != .playing { timeControlStatus = .playing }
      setRate(defaultRate)
    }
  }

  public func pause() {
    pauseCallCount += 1
    timeControlStatus = .paused
    setRate(0.0)
  }

  public func seek(to time: CMTime) {
    seek(to: time) { _ in }
  }

  public func seek(to time: CMTime, completionHandler: @escaping @Sendable (Bool) -> Void) {
    seekRequests.append(time)
    let generation = UUID()
    seekGeneration = generation
    Task { [weak self] in
      guard let self else { return }
      let success = await seekHandler(time)
      let completed = success && seekGeneration == generation
      if completed { currentTimeValue = time }
      completionHandler(completed)
      completedSeekCount += 1
    }
  }

  private var _defaultRate: Float = 1.0
  public var defaultRate: Float { _defaultRate }
  public private(set) var defaultRateRequests: [Float] = []
  public func setDefaultRate(_ defaultRate: Float) {
    defaultRateRequests.append(defaultRate)
    _defaultRate = defaultRate
  }
  private var _rate: Float = 0.0
  public var rate: Float { _rate }
  public func setRate(_ rate: Float) {
    Self.log.debug("setRate: \(rate)")

    _rate = rate

    // Clean up deallocated observations and call active handlers
    rateObservations = rateObservations.compactMap { observationHandler in
      guard observationHandler.observation != nil else { return nil }

      Self.log.debug("Calling active rate handler with: \(rate)")
      observationHandler.handler(rate)
      return observationHandler
    }
  }

  public func observeRate(
    options: NSKeyValueObservingOptions,
    changeHandler: @Sendable @escaping (Float) -> Void
  ) -> NSKeyValueObservation {
    let observation = NSObject().observe(\.description, options: []) { _, _ in }
    rateObservations.append(ObservationHandler(observation: observation, handler: changeHandler))

    if options.contains(.initial) {
      changeHandler(rate)
    }

    return observation
  }

  // MARK: - AVPlayable Time

  public func currentTime() -> CMTime { currentTimeValue }
  public func addPeriodicTimeObserver(
    forInterval interval: CMTime,
    queue: dispatch_queue_t?,
    using block: @escaping @Sendable (CMTime) -> Void
  ) -> Any {
    let id = UUID()
    timeObservers[id] = TimeObserver(interval: interval, queue: queue, block: block)
    return id
  }

  public func removeTimeObserver(_ observer: Any) {
    guard let id = observer as? UUID
    else { Assert.fatal("Removing time observer: \(observer), of wrong type?") }

    timeObservers[id] = nil
    boundaryObservers[id] = nil
  }

  // MARK: - AVPlayable Status

  public private(set) var timeControlStatus: AVPlayer.TimeControlStatus = .paused {
    didSet {
      Self.log.debug("didSet timeControlStatus to: \(timeControlStatus)")
      if timeControlStatus != .waitingToPlayAtSpecifiedRate { reasonForWaitingToPlay = nil }

      // Clean up deallocated observations and call active handlers
      statusObservations = statusObservations.compactMap { observationHandler in
        guard observationHandler.observation != nil else { return nil }

        Self.log.debug("Calling active timeControlStatus handler with: \(timeControlStatus)")
        observationHandler.handler(timeControlStatus, reasonForWaitingToPlay)
        return observationHandler
      }
    }
  }
  public func observeTimeControlStatus(
    options: NSKeyValueObservingOptions,
    changeHandler: @escaping StatusHandler
  ) -> NSKeyValueObservation {
    let observation = NSObject().observe(\.description, options: []) { _, _ in }
    statusObservations.append(ObservationHandler(observation: observation, handler: changeHandler))

    if options.contains(.initial) {
      changeHandler(timeControlStatus, reasonForWaitingToPlay)
    }

    return observation
  }

  public private(set) var reasonForWaitingToPlay: AVPlayer.WaitingReason?

  // MARK: - Testing Manipulators

  public func finishEpisode() {
    Assert.precondition(timeControlStatus == .playing, "Can't finish an episode not playing!")

    guard let current
    else { Assert.fatal("Can't finish an episode that doesn't exist!") }

    Self.log.debug("finishEpisode: \(current)")

    timeControlStatus = .paused
    setRate(0.0)

    nonisolated(unsafe) let notification = Notification(
      name: AVPlayerItem.didPlayToEndTimeNotification,
      object: current
    )
    notifier.continuation(for: AVPlayerItem.didPlayToEndTimeNotification)
      .yield(unsafe notification)
  }

  public func advanceTime(to cmTime: CMTime) {
    currentTimeValue = cmTime
  }

  public func resumePlayback() {
    timeControlStatus = .playing
    setRate(defaultRate)
  }

  public func waitingToPlay(waitingReason: AVPlayer.WaitingReason? = nil) {
    reasonForWaitingToPlay = waitingReason
    timeControlStatus = .waitingToPlayAtSpecifiedRate
  }

  public func queuePlayStatuses(_ statuses: [AVPlayer.TimeControlStatus]) {
    queuedPlayStatuses = statuses
  }
}
