// Copyright Justin Bishop, 2025

public import FactoryKit
public import IdentifiedCollections
import Logging
public import PodHavenKit
public import SwiftUI
public import Tagged

extension Container {
  public var userSettings: Factory<UserSettings> {
    Factory(self) { UserSettings() }.scope(.cached)
  }
}

public struct UserSettings: Sendable {
  public static let transcriptionQueueLengthRange = 10...100

  @PersistedBroadcast("shrinkPlayBarOnScroll") public var shrinkPlayBarOnScroll: Bool = true
  @PersistedBroadcast("cacheSizeLimitGB") public var cacheSizeLimitGB: Double = 1.0
  @PersistedBroadcast("quietAudioProtection") public var quietAudioProtection:
    QuietAudioProtection = .high
  @PersistedBroadcast("silenceMode") public var silenceMode: SilenceMode = .off
  @PersistedBroadcast("defaultPlaybackRate") public var defaultPlaybackRate: Double = 1.0
  @PersistedBroadcast("skipForwardInterval") public var skipForwardInterval: TimeInterval = 30
  @PersistedBroadcast("skipBackwardInterval") public var skipBackwardInterval: TimeInterval = 15
  @PersistedBroadcast("enableUndoSeek") public var enableUndoSeek: Bool = true
  @PersistedBroadcast("commandCenterScrubbingEnabled") public var commandCenterScrubbingEnabled:
    Bool =
      true
  @PersistedBroadcast(Container.shared.maxQueueLength()) public var maxQueueLength: Int
  @PersistedBroadcast("maxTranscriptionQueueLength") public var maxTranscriptionQueueLength: Int =
    50
  @PersistedBroadcast("maxRecommendedEpisodesInUpNext") public var maxRecommendedEpisodesInUpNext:
    Int = 5
  @PersistedBroadcast("showNowPlayingInUpNext") public var showNowPlayingInUpNext: Bool = false
  @PersistedBroadcast("alwaysShowPodcastImageInUpNext") public var alwaysShowPodcastImageInUpNext:
    Bool =
      true
  @PersistedBroadcast("alwaysShowPodcastImageForUpNextRecommendations")
  public var alwaysShowPodcastImageForUpNextRecommendations: Bool = true
  @PersistedBroadcast("alwaysShowPodcastImageForOnDeck") public var alwaysShowPodcastImageForOnDeck:
    Bool =
      false
  @PersistedBroadcast("showTimeRemainingInEpisodeLists") public var showTimeRemainingInEpisodeLists:
    Bool =
      false
  @PersistedBroadcast("autoPlayTopRecommendationWhenQueueEmpty")
  public var autoPlayTopRecommendationWhenQueueEmpty: Bool = true

  @PersistedBroadcast("enableWriteProbe") public var enableWriteProbe: Bool = false

  public enum AppearanceMode: String, Codable, DefaultsStorable, CaseIterable, Identifiable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    public var id: String { rawValue }

    public var colorScheme: ColorScheme? {
      switch self {
      case .system: nil
      case .light: .light
      case .dark: .dark
      }
    }
  }
  @PersistedBroadcast("appearanceMode") public var appearanceMode: AppearanceMode = .system

  public enum NextTrackBehavior: String, Codable, DefaultsStorable, CaseIterable, Identifiable,
    Sendable
  {
    case nextEpisode = "Next Episode"
    case skipInterval = "Skip Interval"
    case nextChapter = "Next Chapter"

    public var id: String { rawValue }
  }
  @PersistedBroadcast("nextTrackBehavior") public var nextTrackBehavior: NextTrackBehavior =
    .skipInterval

  public enum PodcastDisplayMode: String, Codable, DefaultsStorable {
    case grid
    case list
  }
  @PersistedBroadcast("PodcastsList-displayMode")
  public var podcastDisplayMode: PodcastDisplayMode = .grid

  // What the remote Command Center "like" feedback button does to the on-deck
  // episode. `.addTag` carries the tag it assigns; a tag deleted after being
  // chosen is treated as no action until the user picks another.
  public enum CommandCenterLikeAction: Codable, DefaultsStorable, Sendable {
    case love
    case like
    case saveInCache
    case addTag(Tag.ID)

    public func title(tags: IdentifiedArrayOf<Tag>) -> String {
      switch self {
      case .love: "Love"
      case .like: "Like"
      case .saveInCache: "Save in Cache"
      case .addTag(let tagID):
        if let tag = tags[id: tagID] {
          "Tag: \(tag.name)"
        } else {
          "Add Tag"
        }
      }
    }
  }
  @PersistedBroadcast("commandCenterLikeAction")
  public var commandCenterLikeAction: CommandCenterLikeAction = .like

  // What the remote Command Center "dislike" feedback button does to the on-deck
  // episode. See CommandCenterLikeAction for the `.addTag` lifetime note.
  public enum CommandCenterDislikeAction: Codable, DefaultsStorable, Sendable {
    case dislike
    case addTag(Tag.ID)

    public func title(tags: IdentifiedArrayOf<Tag>) -> String {
      switch self {
      case .dislike: "Dislike"
      case .addTag(let tagID):
        if let tag = tags[id: tagID] {
          "Tag: \(tag.name)"
        } else {
          "Add Tag"
        }
      }
    }
  }
  @PersistedBroadcast("commandCenterDislikeAction")
  public var commandCenterDislikeAction: CommandCenterDislikeAction = .dislike

  // The trailing (swipe-left) row actions on episode lists, in display order.
  // The leading (swipe-right) queue actions are fixed and not configurable.
  public enum EpisodeSwipeAction:
    String, Codable, DefaultsStorable, CaseIterable, Identifiable, Sendable
  {
    case playPause = "Play/Pause"
    case rate = "Rate"
    case markFinished = "Mark Finished"
    case cache = "Cache"
    case saveInCache = "Save in Cache"
    case tag = "Tag"
    case transcribe = "Transcribe"

    public var id: String { rawValue }
    public var title: String { rawValue }
  }
  @PersistedBroadcast("episodeSwipeActions")
  public var episodeSwipeActions: [EpisodeSwipeAction] = [.playPause, .rate]

  // "Focused" only centers embeddings on the corpus mean. "Exploratory" also
  // strips the leading principal components, which mostly encode podcast
  // *format*.
  public enum RecommendationDeconeMode:
    String, Codable, DefaultsStorable, CaseIterable, Identifiable, Sendable
  {
    case focused = "Focused"
    case exploratory = "Exploratory"

    public var id: String { rawValue }
  }
  @PersistedBroadcast("recommendationDeconeMode")
  public var recommendationDeconeMode: RecommendationDeconeMode = .focused

  // Weight of the podcast-affinity term in the scoring blend; the similarity
  // term always takes the remainder (1.0 − this). 0.0 = pure content
  // similarity; 0.5 = equal split.
  @PersistedBroadcast("podcastAffinityWeight") public var podcastAffinityWeight: Double = 0.1

  public var boundedMaxTranscriptionQueueLength: Int {
    maxTranscriptionQueueLength.clamped(to: Self.transcriptionQueueLengthRange)
  }

  private static let log = Log.as(LogSubsystem.App.userSettings)

  fileprivate init() {
    Self.log.debug("Initializing user settings")
  }
}
