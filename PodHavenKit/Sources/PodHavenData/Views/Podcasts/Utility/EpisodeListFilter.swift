// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import PodHavenKit

// Two-layer episode filter: a base predicate (sort/recommendation qualifier)
// ANDed with the debounced text query. Saved podcasts match via FTS (so
// descriptions hit), unsaved previews via in-memory searchableString;
// `allEntries` stays the full podcast, only `filteredEntries` narrows.
@MainActor public final class EpisodeListFilter {
  @ObservationIgnored @DynamicInjected(\.longLivedTasks) private var longLivedTasks
  @ObservationIgnored @DynamicInjected(\.observatory) private var observatory
  private static let log = Log.as(LogSubsystem.PodcastsView.detail)

  private let episodeList: PowerList<ListedEpisode>

  public init(episodeList: PowerList<ListedEpisode>) {
    self.episodeList = episodeList
  }

  private enum Activity {
    case active
    case suspended
  }

  private var filterText = ""
  private var podcastID: Podcast.ID?
  private var baseFilter: (@Sendable (ListedEpisode) -> Bool)?
  private var searchFilter: (@Sendable (ListedEpisode) -> Bool)?
  private var observationTask: Task<Void, Never>?
  private var activity = Activity.active

  public func apply(text: String) {
    filterText = text
    restart()
  }

  public func setBaseFilter(_ base: (@Sendable (ListedEpisode) -> Bool)?) {
    baseFilter = base
    updateEpisodeFilter()
  }

  // A saved↔unsaved transition swaps the matching strategy, so the active query
  // is recomputed against the new podcast. Same-podcast updates leave the query
  // unchanged — the live observation already tracks the DB — so they must not
  // tear it down and restart it.
  public func refresh(podcastID: Podcast.ID?) {
    guard self.podcastID != podcastID else { return }
    self.podcastID = podcastID
    guard !filterText.isEmpty else { return }
    restart()
  }

  // Frees the live DB observation while off-screen. Queries that settle while
  // suspended are kept but start no observation until resume().
  public func cancel() {
    activity = .suspended
    observationTask?.cancel()
    observationTask = nil
  }

  // cancel() leaves the saved-podcast FTS observation dead, and refresh() only
  // restarts on a podcast swap, so resume() revives it for the current query.
  // The unsaved in-memory filter needs no revival — its searchFilter survives
  // cancel().
  public func resume() {
    activity = .active
    guard observationTask == nil, podcastID != nil, !filterText.isEmpty else { return }
    restart()
  }

  private func updateEpisodeFilter() {
    switch (baseFilter, searchFilter) {
    case (nil, nil):
      episodeList.filterMethod = nil
    case (let base?, nil):
      episodeList.filterMethod = base
    case (nil, let search?):
      episodeList.filterMethod = search
    case (let base?, let search?):
      episodeList.filterMethod = { base($0) && search($0) }
    }
  }

  private func restart() {
    observationTask?.cancel()
    observationTask = nil

    let text = filterText
    guard !text.isEmpty else {
      searchFilter = nil
      updateEpisodeFilter()
      return
    }

    guard let podcastID else {
      applyInMemorySearch(text)
      return
    }
    guard activity == .active else { return }

    let filter = Episode.Columns.podcastId == podcastID && Episode.matchesText(allWordsIn: text)
    observationTask = longLivedTasks.run { @MainActor [weak self] in
      guard let self else { return }
      do {
        for try await matchedIDs in observatory.episodeIDs(filter: filter) {
          try Task.checkCancellation()
          let ids = Set(matchedIDs)
          searchFilter = { episode in
            guard let episodeID = episode.episodeID else { return false }
            return ids.contains(episodeID)
          }
          updateEpisodeFilter()
        }
      } catch {
        Self.log.caughtError(
          "EpisodeListFilter: text filter failed for podcast \(podcastID)",
          error
        )
        guard !Task.isCancelled else { return }
        observationTask = nil
        applyInMemorySearch(text)
      }
    }
  }

  private func applyInMemorySearch(_ text: String) {
    let terms = text.lowercased().split(separator: /\s+/).map(String.init)
    searchFilter = { episode in
      let searchable = episode.searchableString.lowercased()
      return terms.allSatisfy { searchable.contains($0) }
    }
    updateEpisodeFilter()
  }
}
