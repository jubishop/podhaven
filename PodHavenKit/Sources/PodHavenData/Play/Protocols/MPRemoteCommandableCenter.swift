// Copyright Justin Bishop, 2025

public import Foundation
public import MediaPlayer

public protocol MPRemoteCommandEventable {
  var timestamp: TimeInterval { get }
}

public protocol MPSkipIntervalCommandEventable: MPRemoteCommandEventable {
  var interval: TimeInterval { get }
}

public protocol MPChangePlaybackPositionCommandEventable: MPRemoteCommandEventable {
  var positionTime: TimeInterval { get }
}

public protocol MPChangePlaybackRateCommandEventable: MPRemoteCommandEventable {
  var playbackRate: Float { get }
}

@MainActor
public protocol MPRemoteCommandable: AnyObject {
  // Handlers stay nonisolated: MediaPlayer doesn't document which thread calls them.
  func addCommandTarget(
    handler: @escaping @Sendable (any MPRemoteCommandEventable) -> MPRemoteCommandHandlerStatus
  )
  func removeCommandTarget()
  var isEnabled: Bool { get set }
}

public protocol MPSkipCommandable: MPRemoteCommandable {
  var preferredIntervals: [NSNumber] { get set }
}

public protocol MPChangePlaybackRateCommandable: MPRemoteCommandable {
  var supportedPlaybackRates: [NSNumber] { get set }
}

public protocol MPFeedbackCommandable: MPRemoteCommandable {
  var isActive: Bool { get set }
  var localizedTitle: String { get set }
  var localizedShortTitle: String { get set }
}

@MainActor
public protocol MPRemoteCommandableCenter {
  var play: any MPRemoteCommandable { get }
  var pause: any MPRemoteCommandable { get }
  var togglePlayPause: any MPRemoteCommandable { get }
  var skipForward: any MPSkipCommandable { get }
  var skipBackward: any MPSkipCommandable { get }
  var changePlaybackPosition: any MPRemoteCommandable { get }
  var nextTrack: any MPRemoteCommandable { get }
  var previousTrack: any MPRemoteCommandable { get }
  var changePlaybackRate: any MPChangePlaybackRateCommandable { get }
  var like: any MPFeedbackCommandable { get }
  var dislike: any MPFeedbackCommandable { get }
  var bookmark: any MPFeedbackCommandable { get }
  var rating: any MPRemoteCommandable { get }
}
