// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import Logging
public import Observation
import PodHavenKit
public import Tagged

@Observable @MainActor
public class EpisodesListViewModel:
  ManagingEpisodes,
  SelectableEpisodeList,
  SortableEpisodeList
{
  @ObservationIgnored @DynamicInjected(\.alert) private var alert
  @ObservationIgnored @DynamicInjected(\.navigation) private var navigation
  @ObservationIgnored @DynamicInjected(\.observatory) private var observatory
  @ObservationIgnored @DynamicInjected(\.playManager) private var playManager
  @ObservationIgnored @DynamicInjected(\.queue) private var queue
  @ObservationIgnored @DynamicInjected(\.recommendationEngine) private var recommendationEngine
  @ObservationIgnored @DynamicInjected(\.repo) private var repo
  @ObservationIgnored @DynamicInjected(\.smartListRepo) private var smartListRepo
  @ObservationIgnored @DynamicInjected(\.taskPriority) private var taskPriority

  private static let log = Log.as(LogSubsystem.EpisodesView.list)

  // MARK: - SelectableEpisodeList & SortableEpisodeList

  public var episodeList = PowerList<ListablePodcastEpisode>()

  // recommendationScore is hidden until the engine's scoring cache is warm:
  // a cold cache produces no scores, which collapses the rec sort to an empty
  // list. Reading the engine's observable flag keeps the menu reactive without
  // mirroring it into local state.
  public var allSortMethods: [SmartListSortMethod] {
    SmartListSortMethod.allCases.filter {
      $0 != .recommendationScore || recommendationEngine.hasScoringContext
    }
  }

  // Write-through: the setter persists the pick onto the SmartList row and the
  // row observation reads it back, so the row stays the single source of truth.
  // No optimistic local write — the pick → DB write → observation tick → UI
  // round-trip is fast.
  public var currentSortMethod: SmartListSortMethod {
    get { rowSortMethod }
    set { persistSortMethod(newValue) }
  }

  private var rowSortMethod: SmartListSortMethod

  private func persistSortMethod(_ sortMethod: SmartListSortMethod) {
    Task { [weak self] in
      guard let self else { return }
      do {
        try await smartListRepo.updateSortMethod(smartListID, to: sortMethod)
      } catch {
        Self.log.caughtError(
          "persistSortMethod: failed to persist \(sortMethod.rawValue) for '\(title)'",
          error
        )
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }

  // MARK: - Filter Text

  private var textSearchFilter: SQLExpression {
    Episode.matchesText(allWordsIn: filterText)
  }

  private var filterText = ""

  @ObservationIgnored public lazy var filterDebouncer = Debouncer(
    initialValue: "",
    debounceDuration: .milliseconds(250)
  ) { [weak self] filteredText in
    guard let self else { return }
    self.filterText = filteredText
  }

  // MARK: - State Management

  public enum LoadingState: Equatable {
    case neverLoaded
    case loading
    case loaded
    case failed
  }

  private static let displayLimit = 100
  public let smartListID: SmartList.ID
  public private(set) var title: String
  public private(set) var smartListFilter: SmartListFilter
  public private(set) var showUnreadBadge: Bool
  public private(set) var alwaysShowPodcastImage: Bool
  public private(set) var icon: LucideIcon
  public private(set) var lastSeenEpisodeId: Episode.ID
  public private(set) var loadingState: LoadingState = .neverLoaded

  private var filter: SQLExpression {
    SmartListFilterEngine.sqlExpression(for: smartListFilter)
  }

  // Keys the single `.task(id:)` block in the view. A sort, filter, or
  // filterText change restarts the observation; recommendation scoring runs
  // only while the recommendationScore sort is the one keyed here. Keyed on the
  // SmartListFilter value, not the compiled expression — SQLExpression isn't
  // Hashable.
  @ObservationIgnored private var lastDisplayObservationKey: DisplayObservationKey?
  public struct DisplayObservationKey: Hashable {
    package let sort: SmartListSortMethod
    package let filterText: String
    let filter: SmartListFilter
  }
  public var displayObservationKey: DisplayObservationKey {
    DisplayObservationKey(sort: currentSortMethod, filterText: filterText, filter: smartListFilter)
  }

  // MARK: - Initialization

  public init(smartList: SmartList) {
    self.smartListID = smartList.id
    self.title = smartList.title
    self.smartListFilter = smartList.filter
    self.showUnreadBadge = smartList.showUnreadBadge
    self.alwaysShowPodcastImage = smartList.alwaysShowPodcastImage
    self.icon = smartList.icon
    self.lastSeenEpisodeId = smartList.lastSeenEpisodeId
    self.rowSortMethod = smartList.sortMethod
  }

  // MARK: - Smart List Row Observation

  // Long-lived while the view is on screen; keeps title, filter, and sort in
  // step with edits from the configurator sheet (or this view model's own sort
  // writes). A deleted row pops the Episodes tab back to the hub.
  public func observeSmartList() async {
    do {
      let observation: AsyncValueObservation<SmartList?> = observatory.smartList(smartListID)
      for try await smartList in observation {
        try Task.checkCancellation()
        guard let smartList else {
          Self.log.debug("Smart List '\(title)' was deleted; popping to the hub")
          navigation.episodes.path = []
          return
        }
        if title != smartList.title { title = smartList.title }
        if smartListFilter != smartList.filter { smartListFilter = smartList.filter }
        if showUnreadBadge != smartList.showUnreadBadge {
          showUnreadBadge = smartList.showUnreadBadge
        }
        if alwaysShowPodcastImage != smartList.alwaysShowPodcastImage {
          alwaysShowPodcastImage = smartList.alwaysShowPodcastImage
        }
        if icon != smartList.icon { icon = smartList.icon }
        if lastSeenEpisodeId != smartList.lastSeenEpisodeId {
          lastSeenEpisodeId = smartList.lastSeenEpisodeId
        }
        if rowSortMethod != smartList.sortMethod { rowSortMethod = smartList.sortMethod }
      }
    } catch is CancellationError {
    } catch {
      Self.log.caughtError("observeSmartList: observation failed for '\(title)'", error)
    }
  }

  // MARK: - Display Observation

  public func startDisplayObservation() async {
    let currentKey = displayObservationKey
    let previousKey = lastDisplayObservationKey
    let keyChanged = previousKey != nil && previousKey != currentKey
    lastDisplayObservationKey = currentKey

    // On a standard sort, refining the filter text (same sort and filter) keeps
    // the current rows on screen and updates them in place, so typing in the
    // search field doesn't flash loading or drop its keyboard focus. Rec sort
    // must recompute, and the initial never-loaded state renders as loading
    // until the first observation proves whether an empty result is loaded.
    var requiresLoading = keyChanged
    if currentSortMethod != .recommendationScore,
      let previousKey,
      previousKey.sort == currentKey.sort,
      previousKey.filter == currentKey.filter
    {
      requiresLoading = false
    }

    Self.log.debug(
      """
      Executing display observation for \(title) with key \(currentKey), changed: \(keyChanged)
      """
    )

    if requiresLoading || (loadingState == .failed && episodeList.allEntries.isEmpty) {
      loadingState = .loading
    }

    if currentSortMethod == .recommendationScore {
      await runRecommendationObservation()
    } else {
      await runStandardSortObservation()
    }
  }

  // Runs only while the recommendationScore sort is selected. The candidate
  // observation kicks a pass per candidate-set change; the coordinator owns the
  // `$scoringRevision` trigger.
  private func runRecommendationObservation() async {
    cancelRecommendationWork()
    recommendationCoordinator.startObservations()
    await observeCandidateSet()
  }

  private func observeCandidateSet() async {
    do {
      let observation: AsyncValueObservation<[CandidateEpisode]> =
        observatory.embeddedCandidateEpisodes(filter: filter && textSearchFilter)
      for try await candidates in observation {
        try Task.checkCancellation()

        lastObservedCandidates = candidates
        recommendationCoordinator.refresh()
      }
    } catch is CancellationError {
    } catch {
      Self.log.caughtError(
        "observeCandidateSet: observation failed for episode list '\(title)'",
        error
      )
      handleRecommendationFailure()
    }
  }

  private func runStandardSortObservation() async {
    cancelRecommendationWork()

    do {
      let observation: SettledPlaybackObservation<[ListablePodcastEpisode]> =
        observatory.listablePodcastEpisodes(
          filter: filter && currentSortMethod.sqlFilter && textSearchFilter,
          order: currentSortMethod.sqlOrdering,
          limit: Self.displayLimit
        )
      for try await podcastEpisodes in observation {
        try Task.checkCancellation()
        Self.log.debug("Updating \(podcastEpisodes.count) observed episodes")
        transitionToLoaded(podcastEpisodes)
      }
    } catch is CancellationError {
    } catch {
      Self.log.caughtError(
        "runStandardSortObservation: observation failed for episode list '\(title)'",
        error
      )
      handleLoadingFailure()
    }
  }

  private func transitionToLoaded(_ episodes: [ListablePodcastEpisode]) {
    episodeList.allEntries = IdentifiedArray(uniqueElements: episodes)
    loadingState = .loaded
  }

  private func handleLoadingFailure() {
    guard !Task.isCancelled else { return }
    loadingState = .failed
  }

  // MARK: - Recommendation Hydration

  @ObservationIgnored private var lastObservedCandidates: [CandidateEpisode]?
  @ObservationIgnored private var recommendationHydrationTask: Task<Void, Never>?
  @ObservationIgnored private var hydratedScoreIDs: [Episode.ID] = []

  private func startRecommendationHydration(for topIDs: [Episode.ID]) {
    if hydratedScoreIDs == topIDs,
      let recommendationHydrationTask,
      !recommendationHydrationTask.isCancelled
    {
      return
    }

    recommendationHydrationTask?.cancel()
    hydratedScoreIDs = topIDs

    guard !topIDs.isEmpty else {
      recommendationHydrationTask = nil
      transitionToLoaded([])
      return
    }

    recommendationHydrationTask = Task(priority: taskPriority(.utility)) { [weak self] in
      guard let self else { return }
      do {
        let observation: SettledPlaybackObservation<[ListablePodcastEpisode]> =
          self.observatory.listablePodcastEpisodes(
            filter: topIDs.contains(Episode.Columns.id),
            limit: Self.displayLimit
          )
        for try await listables in observation {
          try Task.checkCancellation()
          let byID = Dictionary(uniqueKeysWithValues: listables.map { ($0.id, $0) })
          var ordered = [ListablePodcastEpisode](capacity: topIDs.count)
          for id in topIDs {
            guard let listable = byID[id] else { continue }
            ordered.append(listable)
          }
          self.transitionToLoaded(ordered)
        }
      } catch is CancellationError {
      } catch {
        Self.log.caughtError(
          "startRecommendationHydration: observation failed for \(topIDs.count) ids",
          error
        )
        self.handleLoadingFailure()
      }
    }
  }

  // MARK: - Recommendations

  private struct ScoredInputsKey: Equatable, Sendable {
    let candidates: [CandidateEpisode]
    let scoringRevision: Int
  }

  @ObservationIgnored
  private lazy var recommendationCoordinator = RecommendationScoringCoordinator<
    ScoredInputsKey, [Episode.ID]
  >(
    makeSnapshot: { [weak self] in
      guard let self, let candidates = lastObservedCandidates else { return nil }
      return ScoredInputsKey(
        candidates: candidates,
        scoringRevision: recommendationEngine.scoringRevision
      )
    },
    // Errors route to `handleRecommendationFailure` (.failed UI) and return
    // `.cancelled` so no fabricated score is applied.
    score: { [weak self] in
      guard let self, let candidates = lastObservedCandidates, !candidates.isEmpty else {
        return .cacheable([])
      }
      do {
        return .cacheable(
          try await recommendationEngine.rankedEpisodeIDs(
            for: candidates,
            limit: Self.displayLimit
          )
        )
      } catch is CancellationError {
        return .cancelled
      } catch {
        Self.log.caughtError("recommendation scoring failed", error)
        handleRecommendationFailure()
        return .cancelled
      }
    },
    apply: { [weak self] in
      guard let self else { return }
      applyRecommendationRanking($0)
    }
  )

  private func applyRecommendationRanking(_ topIDs: [Episode.ID]) {
    Self.log.debug("Recommendation scoring ranked \(topIDs.count) episodes")
    guard currentSortMethod == .recommendationScore else { return }
    startRecommendationHydration(for: topIDs)
  }

  private func handleRecommendationFailure() {
    guard !Task.isCancelled else { return }
    guard currentSortMethod == .recommendationScore else { return }
    loadingState = .failed
  }

  // MARK: - Disappear

  public func disappear() {
    cancelRecommendationWork()
  }

  // The coordinator's score cache deliberately survives teardown.
  private func cancelRecommendationWork() {
    recommendationCoordinator.cancel()
    lastObservedCandidates = nil
    cancelRecommendationHydration()
  }

  private func cancelRecommendationHydration() {
    recommendationHydrationTask?.cancel()
    recommendationHydrationTask = nil
    hydratedScoreIDs = []
  }
}
