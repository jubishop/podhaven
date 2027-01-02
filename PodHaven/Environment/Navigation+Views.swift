// Copyright Justin Bishop, 2027

import FactoryKit
import GRDB
import IdentifiedCollections
import Logging
import PodHavenData
import PodHavenKit
import SwiftUI

// What builds the app's views, which the package can't see.
extension Navigation {
  private static let log = Log.as(LogSubsystem.App.navigation)

  // MARK: - Destinations

  @ViewBuilder
  func navigationDestination(for destination: Destination) -> some View {
    switch destination {
    // Settings destinations
    case .settingsSection(let section):
      switch section {
      case .opml:
        OPMLView().id("opml")
      case .tags:
        TagsSettingsView().id("tags")
      case .swipeActions:
        EpisodeSwipeSettingsView().id("swipeActions")
      case .transcriptionQueue:
        TranscriptionQueueView().id("transcriptionQueue")
      case .feedback:
        FeedbackFormView().id("feedback")
      }

    // Episodes destinations
    case .smartList(let smartListID):
      if let smartList = Container.shared.sharedState().smartLists[id: smartListID] {
        EpisodesListView(viewModel: EpisodesListViewModel(smartList: smartList))
          .id("smartList-\(smartListID)")
      } else {
        deferredHubPop(
          episodes,
          message: "Smart list \(smartListID) missing from sharedState; popping to the hub"
        )
      }

    // Podcasts destinations
    case .podcastsViewType(let viewType):
      switch viewType {
      case .subscribed:
        PodcastsListView(
          viewModel: PodcastsListViewModel(
            title: "Subscribed",
            filter: { $0.filter(Podcast.subscribed) },
            icon: viewType.icon
          )
        )
        .id("subscribed")
      case .unsubscribed:
        PodcastsListView(
          viewModel: PodcastsListViewModel(
            title: "Unsubscribed",
            filter: { $0.filter(Podcast.unsubscribed) },
            icon: viewType.icon
          )
        )
        .id("unsubscribed")
      case .untagged:
        PodcastsListView(
          viewModel: PodcastsListViewModel(
            title: "Untagged",
            filter: { $0.having(Podcast.podcastTags.isEmpty) },
            icon: viewType.icon
          )
        )
        .id("untagged")
      case .tag(let tagID):
        if let tag = Container.shared.sharedState().tags[id: tagID] {
          PodcastsListView(
            viewModel: PodcastsListViewModel(
              title: tag.name,
              filter: Podcast.hasTag(tagID),
              icon: tag.icon
            )
          )
          .id("tag-\(tagID)")
        } else {
          deferredHubPop(
            podcasts,
            message: "Tag \(tagID) missing from sharedState; popping to the hub"
          )
        }
      case .freshnessCadence(let cadence):
        PodcastsListView(
          viewModel: PodcastsListViewModel(
            title: cadence.displayName,
            filter: { $0.filter(Podcast.resolvedFreshnessCadence(cadence)) },
            icon: viewType.icon
          )
        )
        .id("freshness-\(cadence.rawValue)")
      case .queueOnTop:
        PodcastsListView(
          viewModel: PodcastsListViewModel(
            title: "Queue On Top",
            filter: { $0.filter(Podcast.queuesAllEpisodes(.onTop)) },
            icon: viewType.icon
          )
        )
        .id("queueOnTop")
      case .queueOnBottom:
        PodcastsListView(
          viewModel: PodcastsListViewModel(
            title: "Queue On Bottom",
            filter: { $0.filter(Podcast.queuesAllEpisodes(.onBottom)) },
            icon: viewType.icon
          )
        )
        .id("queueOnBottom")
      case .autoCache:
        PodcastsListView(
          viewModel: PodcastsListViewModel(
            title: "Cache",
            filter: { $0.filter(Podcast.cachesAllEpisodes(.cache)) },
            icon: viewType.icon
          )
        )
        .id("autoCache")
      case .autoSave:
        PodcastsListView(
          viewModel: PodcastsListViewModel(
            title: "Save",
            filter: { $0.filter(Podcast.cachesAllEpisodes(.save)) },
            icon: viewType.icon
          )
        )
        .id("autoSave")
      case .notifyNewEpisodes:
        PodcastsListView(
          viewModel: PodcastsListViewModel(
            title: "Notify",
            filter: { $0.filter(Podcast.notifiesNewEpisodes) },
            icon: viewType.icon
          )
        )
        .id("notifyNewEpisodes")
      }

    // Universal destinations
    case .episode(let episode, let startTime):
      // Composite identity: re-opening the same episode with a different startTime
      // must produce a fresh view instance so the auto-play seek triggers anew.
      EpisodeDetailView(viewModel: EpisodeDetailViewModel(episode: episode, startTime: startTime))
        .id("\(episode.id)-\(startTime ?? 0)")
    case .podcast(let podcast):
      PodcastDetailView(viewModel: PodcastDetailViewModel(podcast: podcast))
        .id(podcast.id)
    case .listedPodcast(let listedPodcast):
      // Slot identity (not canonical): a search-result row can resolve to a saved
      // podcast whose feedURL differs from the search-row URL. Using slotID keeps
      // the same view instance across that transition; using canonical id would
      // tear down + recreate the view mid-flow. See ListedPodcast.slotID.
      PodcastDetailView(viewModel: PodcastDetailViewModel(listedPodcast: listedPodcast))
        .id(listedPodcast.slotID)
    case .listedEpisode(let listedEpisode, let similarityScore):
      EpisodeDetailView(
        viewModel: EpisodeDetailViewModel(
          listedEpisode: listedEpisode,
          similarityScore: similarityScore
        )
      )
      .id(listedEpisode.id)
    case .unsavedPodcastSeries(let unsavedPodcastSeries):
      PodcastDetailView(
        viewModel: PodcastDetailViewModel(unsavedPodcastSeries: unsavedPodcastSeries)
      )
      .id(unsavedPodcastSeries.id)
    case .searchDiscovery(let viewModel):
      SearchDiscoveryListView(viewModel: viewModel)
        .id("searchDiscovery-\(viewModel.source.stableID)")
    }
  }

  // A destination whose backing row is gone from the mirror (deleted, or not
  // yet loaded at cold launch) pops its tab to the hub. The pop must be
  // deferred — the destination builder runs during the NavigationStack's
  // update pass, and writing the bound path mid-update is undefined behavior.
  // Color.clear rather than EmptyView because .task never fires on EmptyView.
  private func deferredHubPop(_ manager: PathManager, message: Logger.Message) -> some View {
    Color.clear
      .task {
        Self.log.debug(message)
        manager.path = []
      }
  }

  // MARK: - Now Playing Sheets

  func showOnDeckEpisodeDetail() {
    Self.log.debug("Showing on-deck episode detail sheet")

    currentTab = .upNext
    presentOnDeckEpisodeDetail()
  }

  func presentOnDeckEpisodeDetail() {
    guard let onDeck = Container.shared.sharedState().onDeck else {
      Self.log.debug("presentOnDeckEpisodeDetail: no on-deck episode, skipping sheet")
      return
    }

    Task {
      let podcastEpisode: PodcastEpisode?
      do {
        podcastEpisode = try await Container.shared.repo().podcastEpisode(onDeck.id)
      } catch {
        Self.log.caughtError("presentOnDeckEpisodeDetail: failed to fetch \(onDeck.id)", error)
        if ErrorKit.isRemarkable(error) { Container.shared.alert()(ErrorKit.message(for: error)) }
        return
      }

      guard let podcastEpisode else {
        Self.log.debug("presentOnDeckEpisodeDetail: episode \(onDeck.id) not found, skipping sheet")
        return
      }

      let sheet = Container.shared.sheet()
      sheet(id: podcastEpisode.id) {
        NavigationStack {
          EpisodeDetailView(
            viewModel: EpisodeDetailViewModel(episode: DisplayedEpisode(podcastEpisode))
          )
        }
      }
    }
  }

  func showPlayBarSheet() {
    Self.log.debug("Showing play bar sheet")

    currentTab = .upNext
    presentPlayBarSheet(viewModel: PlayBarViewModel())
  }

  func presentPlayBarSheet(viewModel: PlayBarViewModel) {
    Self.log.debug("Presenting play bar sheet")

    let sheet = Container.shared.sheet()
    sheet { PlayBarSheet(viewModel: viewModel) }
  }
}
