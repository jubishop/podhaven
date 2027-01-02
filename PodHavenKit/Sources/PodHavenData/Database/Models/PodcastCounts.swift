// Copyright Justin Bishop, 2026

import Foundation
public import Tagged

public struct PodcastCounts: Equatable, Sendable {
  public let subscribed: Int
  public let unsubscribed: Int
  public let untagged: Int
  public let byTag: [Tag.ID: Int]
  public let byFreshnessCadence: [FreshnessCadence: Int]
  public let queueOnTop: Int
  public let queueOnBottom: Int
  public let autoCache: Int
  public let autoSave: Int
  public let notifyNewEpisodes: Int

  public init(
    subscribed: Int,
    unsubscribed: Int,
    untagged: Int,
    byTag: [Tag.ID: Int],
    byFreshnessCadence: [FreshnessCadence: Int],
    queueOnTop: Int,
    queueOnBottom: Int,
    autoCache: Int,
    autoSave: Int,
    notifyNewEpisodes: Int
  ) {
    self.subscribed = subscribed
    self.unsubscribed = unsubscribed
    self.untagged = untagged
    self.byTag = byTag
    self.byFreshnessCadence = byFreshnessCadence
    self.queueOnTop = queueOnTop
    self.queueOnBottom = queueOnBottom
    self.autoCache = autoCache
    self.autoSave = autoSave
    self.notifyNewEpisodes = notifyNewEpisodes
  }
}
