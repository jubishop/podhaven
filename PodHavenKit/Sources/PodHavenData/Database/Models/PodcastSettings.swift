// Copyright Justin Bishop, 2026

import Foundation

public struct PodcastSettings: Hashable, Sendable {
  public var silenceMode: SilenceMode?
  public var quietAudioProtection: QuietAudioProtection?
  public var defaultPlaybackRate: Double?
  public var queueAllEpisodes: QueueAllEpisodes
  public var autoQueueLimit: Int?
  public var cacheAllEpisodes: CacheAllEpisodes
  public var alwaysTranscribeNewEpisodes: Bool
  public var notifyNewEpisodes: Bool
  public var freshnessCadence: FreshnessCadence?

  public init(
    silenceMode: SilenceMode? = nil,
    quietAudioProtection: QuietAudioProtection? = nil,
    defaultPlaybackRate: Double? = nil,
    queueAllEpisodes: QueueAllEpisodes,
    autoQueueLimit: Int? = nil,
    cacheAllEpisodes: CacheAllEpisodes,
    alwaysTranscribeNewEpisodes: Bool,
    notifyNewEpisodes: Bool,
    freshnessCadence: FreshnessCadence? = nil
  ) {
    self.silenceMode = silenceMode
    self.quietAudioProtection = quietAudioProtection
    self.defaultPlaybackRate = defaultPlaybackRate
    self.queueAllEpisodes = queueAllEpisodes
    self.autoQueueLimit = autoQueueLimit
    self.cacheAllEpisodes = cacheAllEpisodes
    self.alwaysTranscribeNewEpisodes = alwaysTranscribeNewEpisodes
    self.notifyNewEpisodes = notifyNewEpisodes
    self.freshnessCadence = freshnessCadence
  }

  public static let autoQueueLimitRange = 1...5
  public static let defaultAutoQueueLimit = 3

  public static let defaults = PodcastSettings(
    defaultPlaybackRate: nil,
    queueAllEpisodes: .never,
    autoQueueLimit: nil,
    cacheAllEpisodes: .never,
    alwaysTranscribeNewEpisodes: false,
    notifyNewEpisodes: false,
    freshnessCadence: nil
  )
}
