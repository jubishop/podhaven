// Copyright Justin Bishop, 2025

public import FactoryKit
import Foundation
public import MediaPlayer

extension Container {
  public var mpRemoteCommandCenter: Factory<any MPRemoteCommandableCenter> {
    Factory(self) { MPRemoteCommandCenter.shared() }
  }
}

extension MPRemoteCommandEvent: MPRemoteCommandEventable {}

extension MPSkipIntervalCommandEvent: MPSkipIntervalCommandEventable {}

extension MPChangePlaybackPositionCommandEvent: MPChangePlaybackPositionCommandEventable {}

extension MPChangePlaybackRateCommandEvent: MPChangePlaybackRateCommandEventable {}

extension MPRemoteCommand: MPRemoteCommandable {
  public func addCommandTarget(
    handler: @escaping @Sendable (any MPRemoteCommandEventable) -> MPRemoteCommandHandlerStatus
  ) {
    addTarget { @Sendable event in  // Calls the real MPRemoteCommand.addTarget
      handler(event)
    }
  }

  public func removeCommandTarget() {
    removeTarget(nil)  // Calls the real MPRemoteCommand.removeTarget
  }
}

extension MPSkipIntervalCommand: MPSkipCommandable {}

extension MPChangePlaybackRateCommand: MPChangePlaybackRateCommandable {}

extension MPFeedbackCommand: MPFeedbackCommandable {}

extension MPRemoteCommandCenter: MPRemoteCommandableCenter {
  public var play: any MPRemoteCommandable { playCommand }
  public var pause: any MPRemoteCommandable { pauseCommand }
  public var togglePlayPause: any MPRemoteCommandable { togglePlayPauseCommand }
  public var skipForward: any MPSkipCommandable { skipForwardCommand }
  public var skipBackward: any MPSkipCommandable { skipBackwardCommand }
  public var changePlaybackPosition: any MPRemoteCommandable { changePlaybackPositionCommand }
  public var nextTrack: any MPRemoteCommandable { nextTrackCommand }
  public var previousTrack: any MPRemoteCommandable { previousTrackCommand }
  public var changePlaybackRate: any MPChangePlaybackRateCommandable { changePlaybackRateCommand }
  public var like: any MPFeedbackCommandable { likeCommand }
  public var dislike: any MPFeedbackCommandable { dislikeCommand }
  public var bookmark: any MPFeedbackCommandable { bookmarkCommand }
  public var rating: any MPRemoteCommandable { ratingCommand }
}
