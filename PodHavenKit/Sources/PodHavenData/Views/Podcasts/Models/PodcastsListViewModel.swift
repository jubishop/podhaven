// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import Logging
public import Observation
public import PodHavenKit
public import Tagged

@Observable @MainActor
public class PodcastsListViewModel:
  ManagingPodcasts,
  SelectablePodcastList,
  SortablePodcastList
{
  @ObservationIgnored @DynamicInjected(\.observatory) private var observatory
  @ObservationIgnored @DynamicInjected(\.refreshManager) private var refreshManager
  @ObservationIgnored @DynamicInjected(\.queue) private var queue
  @ObservationIgnored @DynamicInjected(\.userSettings) private var userSettings

  private static let log = Log.as(LogSubsystem.PodcastsView.list)

  // MARK: - SelectablePodcastList & SortablePodcastList

  public var podcastList: PowerList<PodcastWithEpisodeMetadata<ListablePodcast>>

  public enum SortMethod: String, Codable, DefaultsStorable, SortingMethod {
    case byTitle
    case byMostRecentEpisode
    case byMostRecentlyAdded
    case byEpisodeCount
    case byMostRecentlySubscribed

    public var appIcon: AppIcon {
      switch self {
      case .byTitle:
        return .sortByTitle
      case .byMostRecentEpisode:
        return .sortByNewest
      case .byMostRecentlyAdded:
        return .sortByRecentlyAdded
      case .byEpisodeCount:
        return .sortByEpisodeCount
      case .byMostRecentlySubscribed:
        return .sortByRecentlySubscribed
      }
    }

    public var sortMethod:
      @Sendable (
        PodcastWithEpisodeMetadata<ListablePodcast>, PodcastWithEpisodeMetadata<ListablePodcast>
      ) -> Bool
    {
      switch self {
      case .byTitle:
        return { lhs, rhs in lhs.title < rhs.title }
      case .byMostRecentEpisode:
        return { lhs, rhs in
          let lhsDate = lhs.mostRecentEpisodeDate ?? Date.distantPast
          let rhsDate = rhs.mostRecentEpisodeDate ?? Date.distantPast
          return lhsDate > rhsDate
        }
      case .byMostRecentlyAdded:
        return { lhs, rhs in lhs.creationDate > rhs.creationDate }
      case .byEpisodeCount:
        return { lhs, rhs in lhs.episodeCount > rhs.episodeCount }
      case .byMostRecentlySubscribed:
        return { lhs, rhs in
          let lhsDate = lhs.subscriptionDate ?? Date.distantPast
          let rhsDate = rhs.subscriptionDate ?? Date.distantPast
          return lhsDate > rhsDate
        }
      }
    }
  }
  public let allSortMethods = SortMethod.allCases

  @ObservationIgnored @PersistedBroadcast private var persistedSortMethod: SortMethod
  public var currentSortMethod: SortMethod {
    get { persistedSortMethod }
    set {
      $persistedSortMethod.new(newValue)
      podcastList.sortMethod = newValue.sortMethod
    }
  }

  // MARK: - State Management

  public var displayMode: UserSettings.PodcastDisplayMode { userSettings.podcastDisplayMode }

  public func toggleDisplayMode() {
    userSettings.$podcastDisplayMode.new(displayMode == .grid ? .list : .grid)
  }

  public enum LoadingState: Equatable {
    case loading
    case loaded
    case failed
  }

  public let title: String
  let filter: PodcastFilter
  public let icon: LucideIcon
  public private(set) var loadingState = LoadingState.loading

  // MARK: - Initialization

  public init(title: String, filter: @escaping PodcastFilter = { $0 }, icon: LucideIcon = .podcast)
  {
    let persistedSortMethod = PersistedBroadcast(
      wrappedValue: SortMethod.byTitle,
      "PodcastsList-sortMethod-\(title)"
    )
    self._persistedSortMethod = persistedSortMethod

    self.title = title
    self.filter = filter
    self.icon = icon
    self.podcastList = PowerList(
      sortMethod: persistedSortMethod.wrappedValue.sortMethod
    )
  }

  public func execute() async {
    if loadingState == .failed { loadingState = .loading }
    do {
      let observation: AsyncValueObservation<[PodcastWithEpisodeMetadata<ListablePodcast>]> =
        observatory.listablePodcastsWithEpisodeMetadata(filter)
      for try await podcastsWithEpisodeMetadata in observation {
        try Task.checkCancellation()
        Self.log.debug("Updating \(podcastsWithEpisodeMetadata.count) observed podcasts")

        podcastList.allEntries = IdentifiedArray(uniqueElements: podcastsWithEpisodeMetadata)
        if loadingState != .loaded {
          // Sorted rows land after a hop, so wait for them rather than show an
          // empty list.
          await podcastList.waitForFilteredEntries()
          loadingState = .loaded
        }
      }
    } catch {
      Self.log.caughtError("execute: observation failed for podcast list '\(title)'", error)
      guard !Task.isCancelled else { return }
      loadingState = .failed
    }
  }

  // MARK: - ManagingPodcasts

  public func getOrCreatePodcast(_ podcast: ListablePodcast) async throws -> Podcast {
    try await podcast.getPodcast()
  }

  // MARK: - Full Grid Functions

  public func refreshPodcasts() async throws {
    try await refreshManager.performRefresh(
      trigger: .user,
      stalenessThreshold: .minutes(1),
      filter: podcastList.filteredEntryIDs.contains(Podcast.Columns.id)
    )
  }
}
