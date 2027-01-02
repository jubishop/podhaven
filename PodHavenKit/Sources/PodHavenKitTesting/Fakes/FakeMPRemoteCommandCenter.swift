// Copyright Justin Bishop, 2025

public import FactoryKit
public import Foundation
public import MediaPlayer
public import PodHavenData
import PodHavenKit

extension Container {
  public var fakeMPRemoteCommandCenter: Factory<FakeMPRemoteCommandCenter> {
    Factory(self) { FakeMPRemoteCommandCenter() }.scope(.cached)
  }
}

// MARK: - Fake Commands

public protocol FakeMPRemoteCommandable: MPRemoteCommandable {
  var handler: ((any MPRemoteCommandEventable) -> MPRemoteCommandHandlerStatus)? { get set }
  @discardableResult
  func fire(_ event: any MPRemoteCommandEventable) -> MPRemoteCommandHandlerStatus?
}
extension FakeMPRemoteCommandable {
  public func addCommandTarget(
    handler: @escaping @Sendable (any MPRemoteCommandEventable) -> MPRemoteCommandHandlerStatus
  ) {
    self.handler = handler
  }

  public func removeCommandTarget() {
    handler = nil
  }

  @discardableResult
  public func fire(_ event: any MPRemoteCommandEventable) -> MPRemoteCommandHandlerStatus? {
    guard isEnabled else { return nil }
    return handler?(event)
  }
}

// MediaPlayer command objects are not thread-safe, so record writes made off
// the main thread.
public final class FakeMPRemoteCommandWrites: Sendable {
  private let offMainWrites = ThreadSafe<[String]>([])

  public var offMain: [String] { offMainWrites() }

  public func record(_ name: String, _ property: String) {
    guard !Thread.isMainThread else { return }
    offMainWrites { $0.append("\(name).\(property)") }
  }
}

public final class FakeMPRemoteCommand: FakeMPRemoteCommandable {
  private let name: String
  private let writes: FakeMPRemoteCommandWrites

  public var handler: ((any MPRemoteCommandEventable) -> MPRemoteCommandHandlerStatus)? {
    didSet { writes.record(name, "handler") }
  }
  public var isEnabled: Bool = false {
    didSet { writes.record(name, "isEnabled") }
  }

  public nonisolated init(_ name: String, writes: FakeMPRemoteCommandWrites) {
    self.name = name
    self.writes = writes
  }
}

public final class FakeMPSkipCommand: FakeMPRemoteCommandable, MPSkipCommandable {
  private let name: String
  private let writes: FakeMPRemoteCommandWrites

  public var handler: ((any MPRemoteCommandEventable) -> MPRemoteCommandHandlerStatus)? {
    didSet { writes.record(name, "handler") }
  }
  public var isEnabled: Bool = false {
    didSet { writes.record(name, "isEnabled") }
  }
  public var preferredIntervals: [NSNumber] = [] {
    didSet { writes.record(name, "preferredIntervals") }
  }

  public nonisolated init(_ name: String, writes: FakeMPRemoteCommandWrites) {
    self.name = name
    self.writes = writes
  }
}

public final class FakeMPChangePlaybackRateCommand:
  FakeMPRemoteCommandable,
  MPChangePlaybackRateCommandable
{
  private let name: String
  private let writes: FakeMPRemoteCommandWrites

  public var handler: ((any MPRemoteCommandEventable) -> MPRemoteCommandHandlerStatus)? {
    didSet { writes.record(name, "handler") }
  }
  public var isEnabled: Bool = false {
    didSet { writes.record(name, "isEnabled") }
  }
  public var supportedPlaybackRates: [NSNumber] = [] {
    didSet { writes.record(name, "supportedPlaybackRates") }
  }

  public nonisolated init(_ name: String, writes: FakeMPRemoteCommandWrites) {
    self.name = name
    self.writes = writes
  }
}

public final class FakeMPFeedbackCommand: FakeMPRemoteCommandable, MPFeedbackCommandable {
  private let name: String
  private let writes: FakeMPRemoteCommandWrites

  public var handler: ((any MPRemoteCommandEventable) -> MPRemoteCommandHandlerStatus)? {
    didSet { writes.record(name, "handler") }
  }
  public var isEnabled: Bool = false {
    didSet { writes.record(name, "isEnabled") }
  }
  public var isActive: Bool = false {
    didSet { writes.record(name, "isActive") }
  }
  public var localizedTitle: String = "" {
    didSet { writes.record(name, "localizedTitle") }
  }
  public var localizedShortTitle: String = "" {
    didSet { writes.record(name, "localizedShortTitle") }
  }

  public nonisolated init(_ name: String, writes: FakeMPRemoteCommandWrites) {
    self.name = name
    self.writes = writes
  }
}

// MARK: - Fake Events

public class FakeMPRemoteCommandEvent: MPRemoteCommandEventable {
  public let timestamp: TimeInterval

  public init(timestamp: TimeInterval = Date().timeIntervalSinceReferenceDate) {
    self.timestamp = timestamp
  }
}

public class FakeMPSkipIntervalCommandEvent: MPSkipIntervalCommandEventable {
  public let interval: TimeInterval
  public let timestamp: TimeInterval

  public init(
    interval: TimeInterval,
    timestamp: TimeInterval = Date().timeIntervalSinceReferenceDate
  ) {
    self.interval = interval
    self.timestamp = timestamp
  }
}

public class FakeMPChangePlaybackPositionCommandEvent: MPChangePlaybackPositionCommandEventable {
  public let positionTime: TimeInterval
  public let timestamp: TimeInterval

  public init(
    positionTime: TimeInterval,
    timestamp: TimeInterval = Date().timeIntervalSinceReferenceDate
  ) {
    self.positionTime = positionTime
    self.timestamp = timestamp
  }
}

public class FakeMPChangePlaybackRateCommandEvent: MPChangePlaybackRateCommandEventable {
  public let playbackRate: Float
  public let timestamp: TimeInterval

  public init(playbackRate: Float, timestamp: TimeInterval = Date().timeIntervalSinceReferenceDate)
  {
    self.playbackRate = playbackRate
    self.timestamp = timestamp
  }
}

// MARK: - Fake CommandCenter

public final class FakeMPRemoteCommandCenter: MPRemoteCommandableCenter {
  private let _playCommand: FakeMPRemoteCommand
  private let _pauseCommand: FakeMPRemoteCommand
  private let _togglePlayPauseCommand: FakeMPRemoteCommand
  private let _skipForwardCommand: FakeMPSkipCommand
  private let _skipBackwardCommand: FakeMPSkipCommand
  private let _changePlaybackPositionCommand: FakeMPRemoteCommand
  private let _changePlaybackRateCommand: FakeMPChangePlaybackRateCommand
  private let _nextTrackCommand: FakeMPRemoteCommand
  private let _previousTrackCommand: FakeMPRemoteCommand
  private let _likeCommand: FakeMPFeedbackCommand
  private let _dislikeCommand: FakeMPFeedbackCommand
  private let _bookmarkCommand: FakeMPFeedbackCommand
  private let _ratingCommand: FakeMPRemoteCommand

  public nonisolated let writes: FakeMPRemoteCommandWrites

  public nonisolated init() {
    let writes = FakeMPRemoteCommandWrites()
    self.writes = writes
    self._playCommand = FakeMPRemoteCommand("play", writes: writes)
    self._pauseCommand = FakeMPRemoteCommand("pause", writes: writes)
    self._togglePlayPauseCommand = FakeMPRemoteCommand("togglePlayPause", writes: writes)
    self._skipForwardCommand = FakeMPSkipCommand("skipForward", writes: writes)
    self._skipBackwardCommand = FakeMPSkipCommand("skipBackward", writes: writes)
    self._changePlaybackPositionCommand = FakeMPRemoteCommand(
      "changePlaybackPosition",
      writes: writes
    )
    self._changePlaybackRateCommand = FakeMPChangePlaybackRateCommand(
      "changePlaybackRate",
      writes: writes
    )
    self._nextTrackCommand = FakeMPRemoteCommand("nextTrack", writes: writes)
    self._previousTrackCommand = FakeMPRemoteCommand("previousTrack", writes: writes)
    self._likeCommand = FakeMPFeedbackCommand("like", writes: writes)
    self._dislikeCommand = FakeMPFeedbackCommand("dislike", writes: writes)
    self._bookmarkCommand = FakeMPFeedbackCommand("bookmark", writes: writes)
    self._ratingCommand = FakeMPRemoteCommand("rating", writes: writes)
  }

  public var play: any MPRemoteCommandable { _playCommand }
  public var pause: any MPRemoteCommandable { _pauseCommand }
  public var togglePlayPause: any MPRemoteCommandable { _togglePlayPauseCommand }
  public var skipForward: any MPSkipCommandable { _skipForwardCommand }
  public var skipBackward: any MPSkipCommandable { _skipBackwardCommand }
  public var changePlaybackPosition: any MPRemoteCommandable { _changePlaybackPositionCommand }
  public var changePlaybackRate: any MPChangePlaybackRateCommandable { _changePlaybackRateCommand }
  public var nextTrack: any MPRemoteCommandable { _nextTrackCommand }
  public var previousTrack: any MPRemoteCommandable { _previousTrackCommand }
  public var like: any MPFeedbackCommandable { _likeCommand }
  public var dislike: any MPFeedbackCommandable { _dislikeCommand }
  public var bookmark: any MPFeedbackCommandable { _bookmarkCommand }
  public var rating: any MPRemoteCommandable { _ratingCommand }

  // MARK: - Testing Manipulators

  public enum TypedEventCommand: CaseIterable, Sendable {
    case skipForward, skipBackward, changePlaybackPosition, changePlaybackRate
  }

  public func fire(
    _ event: any MPRemoteCommandEventable,
    at command: TypedEventCommand
  ) -> MPRemoteCommandHandlerStatus? {
    switch command {
    case .skipForward: _skipForwardCommand.fire(event)
    case .skipBackward: _skipBackwardCommand.fire(event)
    case .changePlaybackPosition: _changePlaybackPositionCommand.fire(event)
    case .changePlaybackRate: _changePlaybackRateCommand.fire(event)
    }
  }

  public func firePlay() {
    _playCommand.fire(FakeMPRemoteCommandEvent())
  }

  public func firePause() {
    _pauseCommand.fire(FakeMPRemoteCommandEvent())
  }

  public func fireTogglePlayPause() {
    _togglePlayPauseCommand.fire(FakeMPRemoteCommandEvent())
  }

  public func fireSkipForward(_ interval: TimeInterval) {
    let event = FakeMPSkipIntervalCommandEvent(interval: interval)
    _skipForwardCommand.fire(event)
  }

  public func fireSkipBackward(_ interval: TimeInterval) {
    let event = FakeMPSkipIntervalCommandEvent(interval: interval)
    _skipBackwardCommand.fire(event)
  }

  public func fireSeek(to position: TimeInterval) {
    let event = FakeMPChangePlaybackPositionCommandEvent(positionTime: position)
    _changePlaybackPositionCommand.fire(event)
  }

  public func fireChangePlaybackRate(_ rate: Float) {
    let event = FakeMPChangePlaybackRateCommandEvent(playbackRate: rate)
    _changePlaybackRateCommand.fire(event)
  }

  public func fireNextTrack() {
    _nextTrackCommand.fire(FakeMPRemoteCommandEvent())
  }

  public func firePreviousTrack() {
    _previousTrackCommand.fire(FakeMPRemoteCommandEvent())
  }

  public func fireBookmark() {
    _bookmarkCommand.fire(FakeMPRemoteCommandEvent())
  }

  public func fireLike() {
    _likeCommand.fire(FakeMPRemoteCommandEvent())
  }

  public func fireDislike() {
    _dislikeCommand.fire(FakeMPRemoteCommandEvent())
  }
}
