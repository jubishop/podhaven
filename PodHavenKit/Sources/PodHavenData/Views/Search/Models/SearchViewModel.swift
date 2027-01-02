// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import GRDB
public import IdentifiedCollections
import Logging
public import Observation
public import PodHavenKit
public import Tagged

@Observable @MainActor
public class SearchViewModel:
  ManagingPodcasts,
  SelectablePodcastList,
  SortablePodcastList
{
  @ObservationIgnored @DynamicInjected(\.alert) private var alert
  @ObservationIgnored @DynamicInjected(\.iTunesService) private var iTunesService
  @ObservationIgnored @DynamicInjected(\.longLivedTasks) private var longLivedTasks
  @ObservationIgnored @DynamicInjected(\.observatory) private var observatory

  nonisolated private static let log = Log.as(LogSubsystem.SearchView.main)

  // MARK: - Recommendation Collector

  public let recommendationCollector = SearchRecommendationCollector()

  // MARK: - ManagingPodcasts

  public func getOrCreatePodcast(_ listedPodcast: ListedPodcast) async throws -> Podcast {
    try await listedPodcast.getOrCreatePodcast()
  }

  // MARK: - SelectablePodcastList & SortablePodcastList

  public var podcastList = PowerList<PodcastWithEpisodeMetadata<ListedPodcast>>()

  public func saveSelectedPodcasts() async -> [Podcast.ID] {
    await withTaskGroup(of: Result<Podcast.ID, any Error>.self) { group in
      for selectedPodcastWithMetadata in selectedPodcastsWithMetadata {
        group.addTask {
          do {
            return .success(try await selectedPodcastWithMetadata.podcast.getOrCreatePodcast().id)
          } catch {
            Self.log
              .caughtError(
                """
                saveSelectedPodcasts: get/create failed \
                \(selectedPodcastWithMetadata.podcast.title)
                """,
                error
              )
            return .failure(error)
          }
        }
      }

      var podcastIDs: [Podcast.ID] = []
      var firstRemarkableFailure: (any Error)?
      for await result in group {
        switch result {
        case .success(let podcastID):
          podcastIDs.append(podcastID)
        case .failure(let error):
          if firstRemarkableFailure == nil, ErrorKit.isRemarkable(error) {
            firstRemarkableFailure = error
          }
        }
      }
      if let firstRemarkableFailure {
        alert(ErrorKit.message(for: firstRemarkableFailure))
      }
      return podcastIDs
    }
  }

  public enum SortMethod: SortingMethod {
    case byServerOrder
    case byTitle
    case byMostRecentEpisode
    case byEpisodeCount

    public var appIcon: AppIcon {
      switch self {
      case .byServerOrder:
        return .sortByServerOrder
      case .byTitle:
        return .sortByTitle
      case .byMostRecentEpisode:
        return .sortByNewest
      case .byEpisodeCount:
        return .sortByEpisodeCount
      }
    }

    public var sortMethod:
      (
        @Sendable (
          PodcastWithEpisodeMetadata<ListedPodcast>,
          PodcastWithEpisodeMetadata<ListedPodcast>
        ) -> Bool
      )?
    {
      switch self {
      case .byServerOrder:
        return nil
      case .byTitle:
        return { lhs, rhs in lhs.title < rhs.title }
      case .byMostRecentEpisode:
        return { lhs, rhs in
          let lhsDate = lhs.mostRecentEpisodeDate ?? Date.distantPast
          let rhsDate = rhs.mostRecentEpisodeDate ?? Date.distantPast
          return lhsDate > rhsDate
        }
      case .byEpisodeCount:
        return { lhs, rhs in lhs.episodeCount > rhs.episodeCount }
      }
    }
  }

  public let allSortMethods = SortMethod.allCases
  public var currentSortMethod: SortMethod = .byServerOrder {
    didSet {
      podcastList.sortMethod = currentSortMethod.sortMethod
    }
  }

  // MARK: - State Management

  public enum LoadingState: Equatable {
    case idle
    case loading
    case loaded
    case error(String)
  }

  // MARK: - Trending State

  @Observable @MainActor public class TrendingSection: Hashable, @MainActor Identifiable {
    weak var owner: SearchViewModel?
    package let genreID: Int?
    public let icon: AppIcon

    public fileprivate(set) var state: LoadingState = .idle
    public fileprivate(set)
      var results = IdentifiedArrayOf<PodcastWithEpisodeMetadata<ListedPodcast>>(
        id: \.podcast.slotID
      )
    {
      didSet {
        owner?.syncPodcastListToTrendingResults(self)
      }
    }

    fileprivate var task: Task<Void, Never>? = nil

    init(genreID: Int?, icon: AppIcon) {
      self.genreID = genreID
      self.icon = icon
    }

    public var title: String { icon.text }

    // MARK: - Hashable / Identifiable

    nonisolated public var id: AppIcon { icon }
    public static func == (lhs: TrendingSection, rhs: TrendingSection) -> Bool {
      lhs.genreID == rhs.genreID && lhs.icon == rhs.icon
    }
    public func hash(into hasher: inout Hasher) {
      hasher.combine(genreID)
      hasher.combine(icon)
    }
  }
  public let trendingSections: [TrendingSection]

  public private(set) var currentTrendingSection: TrendingSection

  // MARK: - Search State

  // Holds keystrokes before kicking the iTunes search. Independent of the
  // collector's `stableSourceDebounce`, which is a separate hold between an
  // iTunes result emit and RSS fan-out.
  nonisolated package static let searchQueryDebounce: Duration = .milliseconds(400)

  public var searchText: String {
    get { searchDebouncer.currentValue }
    set { searchDebouncer.currentValue = newValue }
  }
  @ObservationIgnored private lazy var searchDebouncer = Debouncer(
    initialValue: "",
    debounceDuration: Self.searchQueryDebounce
  ) { [weak self] _ in
    guard let self else { return }

    if searchedText.isEmpty {
      searchResults.removeAll()
      showTrendingSection(currentTrendingSection)
    } else if await executeSearch() {
      restartObservationForSearchResults()
    }
  }

  public var searchedText: String {
    searchDebouncer.debouncedValue.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public private(set) var searchState: LoadingState = .idle
  package private(set) var searchResults = IdentifiedArrayOf<
    PodcastWithEpisodeMetadata<ListedPodcast>
  >(
    id: \.podcast.slotID
  ) {
    didSet {
      syncPodcastListToSearchResults()
    }
  }
  public var isShowingSearchResults: Bool { !searchedText.isEmpty }

  @ObservationIgnored private var currentResultsObservationTask: Task<Void, Never>?
  @ObservationIgnored private var searchTask: Task<Bool, Never>?

  // MARK: - Initialization

  public init() {
    let topTrendingSection = TrendingSection(genreID: nil, icon: .trendingTop)
    currentTrendingSection = topTrendingSection
    trendingSections = [
      topTrendingSection,
      TrendingSection(genreID: 1301, icon: .trendingArts),
      TrendingSection(genreID: 1321, icon: .trendingBusiness),
      TrendingSection(genreID: 1303, icon: .trendingComedy),
      TrendingSection(genreID: 1304, icon: .trendingEducation),
      TrendingSection(genreID: 1511, icon: .trendingGovernment),
      TrendingSection(genreID: 1512, icon: .trendingHealth),
      TrendingSection(genreID: 1462, icon: .trendingHistory),
      TrendingSection(genreID: 1305, icon: .trendingKids),
      TrendingSection(genreID: 1323, icon: .trendingLeisure),
      TrendingSection(genreID: 1310, icon: .trendingMusic),
      TrendingSection(genreID: 1489, icon: .trendingNews),
      TrendingSection(genreID: 1533, icon: .trendingScience),
      TrendingSection(genreID: 1324, icon: .trendingSocietyCulture),
      TrendingSection(genreID: 1545, icon: .trendingSports),
      TrendingSection(genreID: 1318, icon: .trendingTechnology),
      TrendingSection(genreID: 1488, icon: .trendingTrueCrime),
      TrendingSection(genreID: 1309, icon: .trendingTVFilm),
    ]

    podcastList.sortMethod = currentSortMethod.sortMethod
  }

  public func appear() {
    Self.log.debug("SearchViewModel: appearing")

    for section in trendingSections {
      section.owner = self
    }

    // The initial load (and a retry after a failed one) is the only work appear
    // does; results, the DB observation, the collector, and any in-flight fetch
    // live for this view model's lifetime, so returning to a loading or loaded
    // tab is a no-op.
    if isShowingSearchResults {
      switch searchState {
      case .idle, .error:
        let liveSearchText = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard liveSearchText == searchedText else { return }
        searchState = .loading
        Task { [weak self] in
          guard let self else { return }
          await self.refreshSearch()
        }
      case .loading, .loaded:
        break
      }
      return
    }

    switch currentTrendingSection.state {
    case .idle, .error:
      showTrendingSection(currentTrendingSection)
    case .loading, .loaded:
      break
    }
  }

  // MARK: - Trending

  public func showTrendingSection(_ trendingSection: TrendingSection) {
    currentTrendingSection = trendingSection
    syncPodcastListToTrendingResults(trendingSection)
    if !loadTrendingSection(trendingSection) {
      restartObservationForTrendingSection(trendingSection)
      pushTrendingResultsToCollector(trendingSection)
    }
    syncCollectorActiveSource()
  }

  public func refreshCurrentTrendingSection() async {
    currentTrendingSection.task?.cancel()
    currentTrendingSection.task = nil

    await performTrendingSectionFetch(currentTrendingSection).value
  }

  private func loadTrendingSection(_ trendingSection: TrendingSection) -> Bool {
    switch trendingSection.state {
    case .loaded, .loading:
      return false
    default:
      break
    }

    performTrendingSectionFetch(trendingSection)
    return true
  }

  @discardableResult
  private func performTrendingSectionFetch(_ trendingSection: TrendingSection) -> Task<Void, Never>
  {
    trendingSection.state = .loading

    let task = Task { [weak self, trendingSection] in
      guard let self else { return }

      if await executeTrendingSectionFetch(trendingSection) {
        restartObservationForTrendingSection(trendingSection)
      }

      // A cancelled fetch has already been replaced; its successor owns the handle.
      guard !Task.isCancelled else { return }
      trendingSection.task = nil
    }

    trendingSection.task = task
    return task
  }

  private func executeTrendingSectionFetch(_ trendingSection: TrendingSection) async -> Bool {
    do {
      let results = try await iTunesService.topPodcasts(genreID: trendingSection.genreID, limit: 48)
      try Task.checkCancellation()

      if results.isEmpty {
        trendingSection.results.removeAll()
        trendingSection.state = .error("No podcasts available in this category right now.")
      } else {
        trendingSection.results = IdentifiedArray(
          results.map {
            PodcastWithEpisodeMetadata(
              podcast: ListedPodcast(unsavedSearchResult: $0.podcast),
              episodeCount: $0.episodeCount,
              mostRecentEpisodeDate: $0.mostRecentEpisodeDate
            )
          },
          id: \.podcast.slotID,
          uniquingIDsWith: { _, new in new }
        )
        trendingSection.state = .loaded
        pushTrendingResultsToCollector(trendingSection)
        Self.log.debug(
          """
          Set trending results for trending section: \(trendingSection)
            With \(trendingSection.results.count) trending results.
          """
        )
      }
    } catch {
      Self.log.caughtError(
        """
        executeTrendingSectionFetch: \
        failed for genre \(String(describing: trendingSection.genreID))
        """,
        error
      )
      guard !Task.isCancelled else { return false }

      trendingSection.results.removeAll()
      trendingSection.state = .error(ErrorKit.message(for: error))
    }
    return true
  }

  // MARK: - Searching

  public func refreshSearch() async {
    if await executeSearch() {
      restartObservationForSearchResults()
    }
  }

  private func executeSearch() async -> Bool {
    guard searchedText != "" else { return false }

    searchTask?.cancel()
    searchState = .loading

    let task = Task<Bool, Never> { [weak self] in
      guard let self else { return false }

      let term = searchedText
      do {
        let results = try await self.iTunesService.searchedPodcasts(matching: term, limit: 48)
        try Task.checkCancellation()
        guard term == searchedText else { return false }

        searchResults = IdentifiedArray(
          results.map {
            PodcastWithEpisodeMetadata(
              podcast: ListedPodcast(unsavedSearchResult: $0.podcast),
              episodeCount: $0.episodeCount,
              mostRecentEpisodeDate: $0.mostRecentEpisodeDate
            )
          },
          id: \.podcast.slotID,
          uniquingIDsWith: { _, new in new }
        )
        searchState = .loaded
        pushSearchResultsToCollector(query: term)
        syncCollectorActiveSource()
        Self.log.debug(
          """
          Set search results for search term: \(term)
            With \(results.count) search results.
          """
        )
      } catch {
        Self.log.caughtError("executeSearch: failed for term '\(term)'", error)
        guard !Task.isCancelled, term == searchedText else { return false }

        searchResults.removeAll()
        searchState = .error(ErrorKit.message(for: error))
        pushSearchResultsToCollector(query: term)
        syncCollectorActiveSource()
      }
      return true
    }

    searchTask = task
    return await task.value
  }

  // MARK: - Observation

  private func restartObservationForSearchResults() {
    guard isShowingSearchResults else { return }
    // Capture the term once so a late emission can't reattribute its picks
    // to whatever query happens to be live by then.
    let query = searchedText

    restartObservation(
      feedURLs: Array(searchResults.ids),
      iTunesIDs: searchResults.compactMap(\.podcast.iTunesID)
    ) { [weak self] podcasts in
      guard let self else { return }

      Self.log.debug(
        """
        Observed:
          search term: \(query)
          \(podcasts.count) saved podcasts
        """
      )
      let iTunesIDMapping = self.buildITunesIDMapping(from: searchResults)
      var updatedIDs: Set<FeedURL> = []
      for podcast in podcasts {
        if let (feedURL, updated) = buildUpdatedResult(
          for: podcast,
          in: searchResults,
          iTunesIDMapping: iTunesIDMapping
        ) {
          searchResults[id: feedURL] = updated
          updatedIDs.insert(feedURL)
        } else {
          Self.log.notice("Observed podcast: \(podcast.toString) not showing in search?")
        }
      }

      searchResults = revertDeletedPodcasts(in: searchResults, updatedIDs: updatedIDs)
      syncPodcastListToSearchResults()
      // Re-push so the collector drops rows that just became subscribed.
      pushSearchResultsToCollector(query: query)
    }
  }

  private func restartObservationForTrendingSection(_ trendingSection: TrendingSection) {
    guard !isShowingSearchResults, trendingSection == currentTrendingSection else { return }

    restartObservation(
      feedURLs: Array(trendingSection.results.ids),
      iTunesIDs: trendingSection.results.compactMap(\.podcast.iTunesID)
    ) {
      [weak self, trendingSection] podcasts in
      guard let self else { return }

      Self.log.debug(
        """
        Observed:
          trendingSection: \(trendingSection)
          \(podcasts.count) saved podcasts
        """
      )
      let iTunesIDMapping = self.buildITunesIDMapping(from: trendingSection.results)
      var updatedIDs: Set<FeedURL> = []
      for podcast in podcasts {
        if let (feedURL, updated) = buildUpdatedResult(
          for: podcast,
          in: trendingSection.results,
          iTunesIDMapping: iTunesIDMapping
        ) {
          trendingSection.results[id: feedURL] = updated
          updatedIDs.insert(feedURL)
        } else {
          Self.log.notice("Observed podcast: \(podcast.toString) not showing in trending?")
        }
      }

      trendingSection.results = revertDeletedPodcasts(
        in: trendingSection.results,
        updatedIDs: updatedIDs
      )
      syncPodcastListToTrendingResults(trendingSection)
      // Re-push so the collector drops rows that just became subscribed.
      pushTrendingResultsToCollector(trendingSection)
    }
  }

  private func restartObservation(
    feedURLs: [FeedURL],
    iTunesIDs: [ITunesPodcastID] = [],
    update: @escaping ([PodcastWithEpisodeMetadata<ListablePodcast>]) -> Void
  ) {
    currentResultsObservationTask?.cancel()

    guard !feedURLs.isEmpty else {
      currentResultsObservationTask = nil
      return
    }

    currentResultsObservationTask = longLivedTasks.run { @MainActor [weak self] in
      guard let self else { return }

      do {
        let observation: AsyncValueObservation<[PodcastWithEpisodeMetadata<ListablePodcast>]> =
          observatory.listablePodcastsWithEpisodeMetadata(
            feedURLs,
            iTunesIDs: iTunesIDs
          )

        for try await podcasts in observation {
          try Task.checkCancellation()
          update(podcasts)
        }
      } catch {
        Self.log.caughtError(
          "restartObservation: observation failed for \(feedURLs.count) feed URLs",
          error,
          level: .info
        )
      }
    }
  }

  // MARK: - Deletion Reversion

  private func revertDeletedPodcasts(
    in results: IdentifiedArrayOf<PodcastWithEpisodeMetadata<ListedPodcast>>,
    updatedIDs: Set<FeedURL>
  ) -> IdentifiedArrayOf<PodcastWithEpisodeMetadata<ListedPodcast>> {
    var results = results
    for result in results where !updatedIDs.contains(result.podcast.slotID) {
      if let reverted = revertToUnsaved(result) {
        results[id: result.podcast.slotID] = reverted
      }
    }
    return results
  }

  private func revertToUnsaved(
    _ result: PodcastWithEpisodeMetadata<ListedPodcast>
  ) -> PodcastWithEpisodeMetadata<ListedPodcast>? {
    guard let searchResult = result.podcast.savedSearchResult else { return nil }

    do {
      let unsaved = try searchResult.originalPodcast.toOriginalUnsavedPodcast()
      return PodcastWithEpisodeMetadata(
        podcast: ListedPodcast(unsavedSearchResult: unsaved),
        episodeCount: searchResult.originalEpisodeCount,
        mostRecentEpisodeDate: searchResult.originalMostRecentEpisodeDate
      )
    } catch {
      Self.log.caughtError("revertToUnsaved: failed for \(result.podcast.title)", error)
      return nil
    }
  }

  // MARK: - iTunesID Matching Helpers

  private func originalSearchData(
    for result: PodcastWithEpisodeMetadata<ListedPodcast>
  ) -> ListedPodcast.SearchMetadata? {
    result.podcast.searchMetadata(
      episodeCount: result.episodeCount,
      mostRecentEpisodeDate: result.mostRecentEpisodeDate
    )
  }

  private func buildITunesIDMapping(
    from results: IdentifiedArrayOf<PodcastWithEpisodeMetadata<ListedPodcast>>
  ) -> [ITunesPodcastID: FeedURL] {
    var mapping: [ITunesPodcastID: FeedURL] = [:]
    for result in results {
      if let iTunesID = result.podcast.iTunesID {
        mapping[iTunesID] = result.podcast.slotID
      }
    }
    return mapping
  }

  private func buildUpdatedResult(
    for podcast: PodcastWithEpisodeMetadata<ListablePodcast>,
    in results: IdentifiedArrayOf<PodcastWithEpisodeMetadata<ListedPodcast>>,
    iTunesIDMapping: [ITunesPodcastID: FeedURL]
  ) -> (feedURL: FeedURL, result: PodcastWithEpisodeMetadata<ListedPodcast>)? {
    // Find which feedURL slot this saved podcast occupies in results
    if let currentResult = results[id: podcast.feedURL],
      let originalSearchData = originalSearchData(for: currentResult)
    {
      return (
        podcast.feedURL,
        PodcastWithEpisodeMetadata(
          podcast: ListedPodcast(
            savedSearchResult: SavedSearchResultPodcast(
              resultFeedURL: podcast.feedURL,
              originalPodcast: originalSearchData.podcast,
              originalEpisodeCount: originalSearchData.episodeCount,
              originalMostRecentEpisodeDate: originalSearchData.mostRecentEpisodeDate,
              savedPodcast: podcast.podcast
            )
          ),
          episodeCount: podcast.episodeCount,
          mostRecentEpisodeDate: podcast.mostRecentEpisodeDate,
          tagIDs: podcast.tagIDs,
          resolvedFreshnessCadence: podcast.resolvedFreshnessCadence
        )
      )
    }

    guard let iTunesID = podcast.iTunesID,
      let searchFeedURL = iTunesIDMapping[iTunesID],
      let currentResult = results[id: searchFeedURL],
      let originalSearchData = originalSearchData(for: currentResult)
    else {
      return nil
    }
    return (
      searchFeedURL,
      PodcastWithEpisodeMetadata(
        podcast: ListedPodcast(
          savedSearchResult: SavedSearchResultPodcast(
            resultFeedURL: searchFeedURL,
            originalPodcast: originalSearchData.podcast,
            originalEpisodeCount: originalSearchData.episodeCount,
            originalMostRecentEpisodeDate: originalSearchData.mostRecentEpisodeDate,
            savedPodcast: podcast.podcast
          )
        ),
        episodeCount: podcast.episodeCount,
        mostRecentEpisodeDate: podcast.mostRecentEpisodeDate,
        tagIDs: podcast.tagIDs,
        resolvedFreshnessCadence: podcast.resolvedFreshnessCadence
      )
    )
  }

  // MARK: - Podcast List Syncing

  private func syncPodcastListToSearchResults() {
    guard isShowingSearchResults else { return }
    podcastList.allEntries = searchResults
  }

  fileprivate func syncPodcastListToTrendingResults(_ trendingSection: TrendingSection) {
    guard !isShowingSearchResults, trendingSection == currentTrendingSection else { return }
    podcastList.allEntries = trendingSection.results
  }

  // MARK: - Recommendation Collector Wiring

  fileprivate func syncCollectorActiveSource() {
    let source: SearchRecommendationCollector.Source?
    if isShowingSearchResults {
      source = .search(query: searchedText)
    } else {
      source = .trending(
        .init(
          genreID: currentTrendingSection.genreID,
          title: currentTrendingSection.title
        )
      )
    }
    recommendationCollector.setActiveSource(source)
  }

  fileprivate func pushTrendingResultsToCollector(_ trendingSection: TrendingSection) {
    guard trendingSection.state == .loaded, !trendingSection.results.isEmpty else { return }
    recommendationCollector.recordSourcePodcasts(
      source: .trending(.init(genreID: trendingSection.genreID, title: trendingSection.title)),
      podcasts: Array(trendingSection.results)
    )
  }

  fileprivate func pushSearchResultsToCollector(query: String) {
    guard !query.isEmpty else { return }
    recommendationCollector.recordSourcePodcasts(
      source: .search(query: query),
      podcasts: Array(searchResults)
    )
  }
}
