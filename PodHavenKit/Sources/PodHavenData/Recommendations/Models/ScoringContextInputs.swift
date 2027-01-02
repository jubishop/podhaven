// Copyright Justin Bishop, 2026

import Foundation
public import IdentifiedCollections
public import Tagged

// Built by `RecommendationRepo.scoringContextInputs(_:embeddingRevision:partialSignals:)`
// and consumed in two places: the GRDB observation passes an empty fetcher (so
// `playbackCoverage`/`lastPlayedDate` stay out of the tracked region —
// otherwise every 3-second `updatePlayback` would wake it), and the
// engine's debounced rebuild passes a real `PartialSignal` fetcher.
//
// `signalEmbeddings` and `hasAnyEmbeddings` cover only the requested embedding
// revision. `currentRecipeEmbeddingCount` counts that revision's rows embedded
// under the current `EmbeddingService.recipeVersion`, and is a count rather
// than a bool so a new row, or one re-embedded after a revision change or
// recipe bump, on an unrated/partial-listen episode still produces a different
// value (a bool would stay `true` forever and `removeDuplicates()` on the
// observation would swallow the emit).
public struct ScoringContextInputs: Sendable, Equatable {
  public let ratedSignals: [SignalEpisode]
  public let partialSignals: [PartialSignal]
  public let signalEmbeddings: IdentifiedArray<Episode.ID, EpisodeEmbedding>
  public let hasAnyEmbeddings: Bool
  public let currentRecipeEmbeddingCount: Int
  public let freshnessCadences: [Podcast.ID: FreshnessCadence]

  public init(
    ratedSignals: [SignalEpisode],
    partialSignals: [PartialSignal],
    signalEmbeddings: IdentifiedArray<Episode.ID, EpisodeEmbedding>,
    hasAnyEmbeddings: Bool,
    currentRecipeEmbeddingCount: Int,
    freshnessCadences: [Podcast.ID: FreshnessCadence]
  ) {
    self.ratedSignals = ratedSignals
    self.partialSignals = partialSignals
    self.signalEmbeddings = signalEmbeddings
    self.hasAnyEmbeddings = hasAnyEmbeddings
    self.currentRecipeEmbeddingCount = currentRecipeEmbeddingCount
    self.freshnessCadences = freshnessCadences
  }
}
