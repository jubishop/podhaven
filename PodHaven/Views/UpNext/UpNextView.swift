// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import IdentifiedCollections
import PodHavenData
import PodHavenKit
import SwiftUI

struct UpNextView: View {
  @DynamicInjected(\.navigation) private var navigation
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.userSettings) private var userSettings

  @State private var viewModel: UpNextViewModel
  @State private var onDeckViewModel = OnDeckViewModel()

  init(viewModel: UpNextViewModel) {
    self.viewModel = viewModel
  }

  var body: some View {
    NavStack(manager: navigation.upNext) {
      List {
        ForEach(viewModel.episodeList.allEntries) { podcastEpisode in
          upNextListView(
            podcastEpisode,
            alwaysShowPodcastImage: userSettings.alwaysShowPodcastImageInUpNext
          )
          .listRow()
          .episodeSwipeActions(viewModel: viewModel, episode: podcastEpisode)
          .episodeContextMenu(viewModel: viewModel, episode: podcastEpisode)
        }
        .onMove(perform: viewModel.moveEpisode)

        if !viewModel.recommendedEpisodes.isEmpty {
          TitledSection("Recommended") {
            ForEach(viewModel.recommendedEpisodes) { recommendedEpisode in
              upNextListView(
                recommendedEpisode,
                alwaysShowPodcastImage: userSettings.alwaysShowPodcastImageForUpNextRecommendations
              )
              .listRow()
              .episodeSwipeActions(viewModel: viewModel, episode: recommendedEpisode)
              .episodeContextMenu(viewModel: viewModel, episode: recommendedEpisode)
            }
          }
        }
      }
      .safeAreaInset(edge: .top, spacing: 12) {
        if userSettings.showNowPlayingInUpNext, let onDeck = sharedState.onDeck {
          EpisodeListView(
            episode: onDeck,
            alwaysShowPodcastImage: userSettings.alwaysShowPodcastImageForOnDeck
          )
          .dynamicTypeSize(.small ... .xxxLarge)
          .padding()
          .glassEffect(in: RoundedRectangle(cornerRadius: 12))
          .contentShape(Rectangle())
          .onTapGesture { navigation.presentOnDeckEpisodeDetail() }
          .episodeSwipeActions(viewModel: onDeckViewModel, episode: onDeck)
          .episodeContextMenu(viewModel: onDeckViewModel, episode: onDeck)
          .swipeActionsContainer()
          .listMargins()
        }
      }
      .refreshable { viewModel.refreshQueue() }
      .navigationTitle("Up Next")
      .environment(\.editMode, $viewModel.editMode.environmentValue)
      .motionAnimation(.default, value: viewModel.episodeList.allEntries)
      .toolbar { toolbar }
      .toolbarRole(.editor)
      .motionAnimation(.default, value: viewModel.episodeList.isSelecting)
    }
    .task(viewModel.execute)
  }

  // MARK: - Toolbar

  @ToolbarContentBuilder
  private var toolbar: some ToolbarContent {
    ToolbarItem(placement: .topBarLeading) {
      HStack(spacing: 4) {
        AppIcon.duration.image
        Text(viewModel.totalQueueTime.shortDescription)
          .foregroundStyle(.muted)
          .fixedSize()
      }
      .font(.caption)
    }
    .sharedBackgroundVisibility(.hidden)

    ToolbarItem(placement: .primaryAction) {
      Menu(
        content: {
          ForEach(viewModel.allSortMethods, id: \.self) { sortMethod in
            sortMethod.appIcon.labelButton {
              viewModel.sort(by: sortMethod)
            }
          }
        },
        label: {
          AppIcon.sort.image
        }
      )
    }

    selectableEpisodesToolbarItems(viewModel: viewModel)
  }

  // MARK: - Episode List

  @ViewBuilder
  func upNextListView(
    _ podcastEpisode: ListablePodcastEpisode,
    alwaysShowPodcastImage: Bool
  ) -> some View {
    let episodeListView = EpisodeListView(
      episode: podcastEpisode,
      alwaysShowPodcastImage: alwaysShowPodcastImage,
      isSelecting: viewModel.episodeList.isSelecting,
      isSelected: $viewModel.episodeList.isSelected[podcastEpisode.id]
    )
    .listRowSeparator()

    if viewModel.episodeList.isSelecting {
      episodeListView
    } else {
      NavigationLink(
        value: Navigation.Destination.listedEpisode(ListedEpisode(podcastEpisode)),
        label: { episodeListView }
      )
    }
  }
}
