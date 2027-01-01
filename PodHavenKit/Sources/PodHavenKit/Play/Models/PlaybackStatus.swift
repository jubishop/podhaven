// Copyright Justin Bishop, 2025

public enum PlaybackStatus: Codable, DefaultsStorable, Equatable, CustomStringConvertible, Sendable
{
  case loading(String)
  case paused, playing, stopped, waiting

  public var loading: Bool {
    if case .loading = self { return true }
    return false
  }

  public var loadingTitle: String? {
    if case .loading(let title) = self { return title }
    return nil
  }

  public var paused: Bool {
    if case .paused = self { return true }
    return false
  }

  public var playing: Bool {
    if case .playing = self { return true }
    return false
  }

  public var stopped: Bool {
    if case .stopped = self { return true }
    return false
  }

  public var waiting: Bool {
    if case .waiting = self { return true }
    return false
  }

  // The status a scheduled widget-timeline fallback entry should show if the app
  // is killed before pushing a fresh reload: active states decay to a safe
  // resting state, settled states need no fallback.
  public var widgetFallback: PlaybackStatus? {
    switch self {
    case .playing, .waiting: .paused
    case .loading: .stopped
    case .paused, .stopped: nil
    }
  }

  public var description: String {
    switch self {
    case .loading(let title):
      return "loading(\(title))"
    case .paused:
      return "paused"
    case .playing:
      return "playing"
    case .stopped:
      return "stopped"
    case .waiting:
      return "waiting"
    }
  }
}
