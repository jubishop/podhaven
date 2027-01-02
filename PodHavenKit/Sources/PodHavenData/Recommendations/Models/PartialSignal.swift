// Copyright Justin Bishop, 2026

import CoreMedia
public import Foundation
public import GRDB
import PodHavenKit
public import Tagged

// Read-on-rebuild only. `playbackCoverage` and `lastPlayedDate` here must
// not enter any GRDB observation — go through the debounced rebuild's
// `allScoringContextInputs(embeddingRevision:)`, never `_observe`.
public struct PartialSignal:
  Sendable,
  Identifiable,
  Equatable,
  FetchableRecord,
  TableRecord
{
  // Both must be met. The absolute floor catches long-episode autoplay-skip
  // cases where the ratio alone would qualify; the ratio floor catches
  // short-clip cases where seconds alone would.
  static let minCoveredSeconds: Int = 60
  static let minCoverageRatio: Double = 0.10

  public static let databaseTableName: String = Episode.databaseTableName
  public static var databaseSelection: [any SQLSelectable] {
    [
      Episode.Columns.id,
      Episode.Columns.podcastId,
      Episode.Columns.duration,
      Episode.Columns.playbackCoverage,
      Episode.Columns.lastPlayedDate,
    ]
  }

  public let id: Episode.ID
  public let podcastID: Podcast.ID
  public let coveredSeconds: Int
  public let coverageRatio: Double
  public let lastPlayedDate: Date?

  public init(row: Row) throws {
    self.id = row[Episode.Columns.id]
    self.podcastID = row[Episode.Columns.podcastId]
    self.lastPlayedDate = row[Episode.Columns.lastPlayedDate]

    guard let bitmap: Data = row[Episode.Columns.playbackCoverage] else {
      Assert.fatal("PartialSignal requires Episode.hasCoverage filter; row had nil bitmap")
    }

    let duration: CMTime? = row[Episode.Columns.duration]
    let durationSeconds = duration?.positiveFiniteSeconds ?? 0
    if durationSeconds > 0 {
      let coverage = PlaybackCoverage(durationSeconds: durationSeconds, data: bitmap)
      self.coveredSeconds = coverage.coveredSeconds
      self.coverageRatio = coverage.ratio
    } else {
      self.coveredSeconds = 0
      self.coverageRatio = 0
    }
  }

  public var meetsSignalThreshold: Bool {
    coveredSeconds >= Self.minCoveredSeconds && coverageRatio >= Self.minCoverageRatio
  }
}
