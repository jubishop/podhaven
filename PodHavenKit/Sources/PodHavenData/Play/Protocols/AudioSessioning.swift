// Copyright Justin Bishop, 2026

public protocol AudioSessioning: Sendable {
  var category: AudioSession.Category { get }
  var mode: AudioSession.Mode { get }
  var routeSharingPolicy: AudioSession.RouteSharingPolicy { get }
  var isOtherAudioPlaying: Bool { get }
  var currentRouteOutputs: [AudioSession.Port] { get }

  func setCategory(
    _ category: AudioSession.Category,
    mode: AudioSession.Mode,
    policy: AudioSession.RouteSharingPolicy
  ) throws
  func setMode(_ mode: AudioSession.Mode) throws
  func setActive(_ active: Bool, options: AudioSession.SetActiveOptions) throws
}
