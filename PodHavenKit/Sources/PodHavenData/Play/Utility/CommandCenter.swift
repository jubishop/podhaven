// Copyright Justin Bishop, 2025

public import FactoryKit
public import Foundation
import Logging
import MediaPlayer
import PodHavenKit

extension Container {
  public var commandCenterStream:
    Factory<
      (
        stream: AsyncStream<CommandCenter.Command>,
        continuation: AsyncStream<CommandCenter.Command>.Continuation
      )
    >
  {
    Factory(self) {
      AsyncStream.makeStream(of: CommandCenter.Command.self)
    }
    .scope(.cached)
  }
}

@MainActor
public enum CommandCenter: Sendable {
  public enum Command: Sendable {
    case play, pause, togglePlayPause
    case skipBackward(TimeInterval)
    case skipForward(TimeInterval)
    case playbackPosition(
      TimeInterval,
      sourceEpisodeID: Episode.ID?,
      eventTimestamp: TimeInterval
    )
    case changePlaybackRate(Float)
    case nextEpisode
    case previousEpisode
    case bookmark(sourceEpisodeID: Episode.ID?)
    case like(sourceEpisodeID: Episode.ID?)
    case dislike(sourceEpisodeID: Episode.ID?)
  }

  private nonisolated static let log = Log.as(LogSubsystem.Play.commandCenter)

  public static func registerRemoteCommandHandlers() {
    log.debug("Now registering remote command handlers")

    let prepareForPlayback = Container.shared.prepareForPlayback()
    let commandCenter = Container.shared.mpRemoteCommandCenter()
    let continuation = Container.shared.commandCenterStream().continuation

    // Each command waits for the one before it so they're handled in arrival order.
    let latestCommand = ThreadSafe<Task<Void, Never>?>(nil)
    let yield: @Sendable (Command) -> Void = { command in
      log.debug("Remote command received: \(command)")
      latestCommand { latest in
        let previous = latest
        latest = Task {
          await previous?.value
          await prepareForPlayback()
          continuation.yield(command)
        }
      }
    }

    commandCenter.play.removeCommandTarget()
    commandCenter.pause.removeCommandTarget()
    commandCenter.togglePlayPause.removeCommandTarget()
    commandCenter.skipForward.removeCommandTarget()
    commandCenter.skipBackward.removeCommandTarget()
    commandCenter.changePlaybackPosition.removeCommandTarget()
    commandCenter.changePlaybackRate.removeCommandTarget()
    commandCenter.nextTrack.removeCommandTarget()
    commandCenter.previousTrack.removeCommandTarget()
    commandCenter.bookmark.removeCommandTarget()
    commandCenter.like.removeCommandTarget()
    commandCenter.dislike.removeCommandTarget()

    commandCenter.play.addCommandTarget { event in
      yield(.play)
      return .success
    }
    commandCenter.pause.addCommandTarget { event in
      yield(.pause)
      return .success
    }
    commandCenter.togglePlayPause.addCommandTarget { event in
      yield(.togglePlayPause)
      return .success
    }
    commandCenter.skipForward.addCommandTarget { event in
      guard let skipEvent = event as? any MPSkipIntervalCommandEventable else {
        log.warning("Ignoring skipForward event of unexpected type \(type(of: event))")
        return .commandFailed
      }

      yield(.skipForward(skipEvent.interval))
      return .success
    }
    commandCenter.skipBackward.addCommandTarget { event in
      guard let skipEvent = event as? any MPSkipIntervalCommandEventable else {
        log.warning("Ignoring skipBackward event of unexpected type \(type(of: event))")
        return .commandFailed
      }

      yield(.skipBackward(skipEvent.interval))
      return .success
    }
    commandCenter.changePlaybackPosition.addCommandTarget { event in
      guard let positionEvent = event as? any MPChangePlaybackPositionCommandEventable else {
        log.warning("Ignoring changePlaybackPosition event of unexpected type \(type(of: event))")
        return .commandFailed
      }

      yield(
        .playbackPosition(
          positionEvent.positionTime,
          sourceEpisodeID: Container.shared.sharedState().$onDeck.value?.id,
          eventTimestamp: positionEvent.timestamp
        )
      )
      return .success
    }
    commandCenter.changePlaybackRate.supportedPlaybackRates =
      stride(from: 0.8, through: 2.0, by: 0.1).map { NSNumber(value: $0) }
    commandCenter.changePlaybackRate.addCommandTarget { event in
      guard let rateEvent = event as? any MPChangePlaybackRateCommandEventable else {
        log.warning("Ignoring changePlaybackRate event of unexpected type \(type(of: event))")
        return .commandFailed
      }

      yield(.changePlaybackRate(rateEvent.playbackRate))
      return .success
    }
    commandCenter.nextTrack.addCommandTarget { event in
      yield(.nextEpisode)
      return .success
    }
    commandCenter.previousTrack.addCommandTarget { event in
      yield(.previousEpisode)
      return .success
    }
    commandCenter.bookmark.localizedTitle = "Save in Cache"
    commandCenter.bookmark.localizedShortTitle = "Save"
    commandCenter.bookmark.addCommandTarget { event in
      yield(.bookmark(sourceEpisodeID: Container.shared.sharedState().$onDeck.value?.id))
      return .success
    }
    commandCenter.like.addCommandTarget { event in
      yield(.like(sourceEpisodeID: Container.shared.sharedState().$onDeck.value?.id))
      return .success
    }
    commandCenter.dislike.addCommandTarget { event in
      yield(.dislike(sourceEpisodeID: Container.shared.sharedState().$onDeck.value?.id))
      return .success
    }

    commandCenter.play.isEnabled = true
    commandCenter.pause.isEnabled = true
    commandCenter.togglePlayPause.isEnabled = true
    commandCenter.skipForward.isEnabled = true
    commandCenter.skipBackward.isEnabled = true
    commandCenter.changePlaybackRate.isEnabled = true
    commandCenter.bookmark.isEnabled = true
    commandCenter.like.isEnabled = true
    commandCenter.dislike.isEnabled = true
    commandCenter.rating.isEnabled = false

    updateSkipIntervals()
    updateNextTrack()
    updateScrubbing()
    updateBookmark()
    updateFeedbackCommands()
  }

  public static func updateFeedbackCommands() {
    let userSettings = Container.shared.userSettings()
    let sharedState = Container.shared.sharedState()
    let onDeck = sharedState.$onDeck.value
    let tags = sharedState.$tags.value
    let commandCenter = Container.shared.mpRemoteCommandCenter()

    let likeAction = userSettings.commandCenterLikeAction
    let dislikeAction = userSettings.commandCenterDislikeAction
    apply(
      title: likeAction.title(tags: tags),
      isActive: likeIsActive(likeAction, onDeck: onDeck),
      to: commandCenter.like
    )
    apply(
      title: dislikeAction.title(tags: tags),
      isActive: dislikeIsActive(dislikeAction, onDeck: onDeck),
      to: commandCenter.dislike
    )
  }

  // Only writes properties that changed, since this runs on every on-deck
  // emission (including per-tick currentTime updates).
  private static func apply(
    title: String,
    isActive: Bool,
    to command: any MPFeedbackCommandable
  ) {
    if command.localizedTitle != title {
      log.debug("updateFeedbackCommands: title '\(title)'")
      command.localizedTitle = title
      command.localizedShortTitle = title
    }
    if command.isActive != isActive {
      log.debug("updateFeedbackCommands: '\(title)' isActive: \(isActive)")
      command.isActive = isActive
    }
  }

  private static func likeIsActive(
    _ action: UserSettings.CommandCenterLikeAction,
    onDeck: OnDeck?
  ) -> Bool {
    guard let onDeck else { return false }
    switch action {
    case .love: return onDeck.rating == .loved
    case .like: return onDeck.rating == .liked
    case .saveInCache: return onDeck.saveInCache
    case .addTag(let tagID): return onDeck.tagIDs.contains(tagID)
    }
  }

  private static func dislikeIsActive(
    _ action: UserSettings.CommandCenterDislikeAction,
    onDeck: OnDeck?
  ) -> Bool {
    guard let onDeck else { return false }
    switch action {
    case .dislike: return onDeck.rating == .disliked
    case .addTag(let tagID): return onDeck.tagIDs.contains(tagID)
    }
  }

  public static func updateBookmark() {
    let saveInCache = Container.shared.sharedState().$onDeck.value?.saveInCache ?? false
    let bookmark = Container.shared.mpRemoteCommandCenter().bookmark
    guard bookmark.isActive != saveInCache else { return }

    log.debug("updateBookmark: bookmark isActive: \(saveInCache)")
    bookmark.isActive = saveInCache
  }

  public static func updateScrubbing() {
    let enabled = Container.shared.userSettings().commandCenterScrubbingEnabled
    log.debug("updateScrubbing: changePlaybackPosition enabled: \(enabled)")

    Container.shared.mpRemoteCommandCenter().changePlaybackPosition.isEnabled = enabled
  }

  public static func updateSkipIntervals() {
    let userSettings = Container.shared.userSettings()
    log.debug(
      """
      updateSkipIntervals: forward \(userSettings.skipForwardInterval)s, \
      backward \(userSettings.skipBackwardInterval)s
      """
    )

    let commandCenter = Container.shared.mpRemoteCommandCenter()
    commandCenter.skipForward.preferredIntervals = [userSettings.skipForwardInterval as NSNumber]
    commandCenter.skipBackward.preferredIntervals = [userSettings.skipBackwardInterval as NSNumber]
  }

  public static func updateNextTrack() {
    let commandCenter = Container.shared.mpRemoteCommandCenter()
    let sharedState = Container.shared.sharedState()
    let onDeckID = sharedState.$onDeck.value?.id
    let previousTrackEnabled = onDeckID != nil
    commandCenter.previousTrack.isEnabled = previousTrackEnabled
    log.debug(
      """
      updateNextTrack: previousTrack enabled: \(previousTrackEnabled) \
      (onDeckID: \(String(describing: onDeckID)))
      """
    )

    switch Container.shared.userSettings().nextTrackBehavior {
    case .nextEpisode:
      let queueCount = sharedState.$queuedPodcastEpisodes.value.count
      let enabled = queueCount > 0
      log.debug("updateNextTrack: nextEpisode, enabled: \(enabled) (queueCount: \(queueCount))")
      commandCenter.nextTrack.isEnabled = enabled
    case .skipInterval, .nextChapter:
      log.debug("updateNextTrack: enabled (skipInterval/nextChapter)")
      commandCenter.nextTrack.isEnabled = true
    }
  }
}
