// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import IdentifiedCollections
import Logging
import PodHavenData
import PodHavenKit
import SwiftUI

struct EpisodesListView: View {
  @DynamicInjected(\.alert) private var alert
  @DynamicInjected(\.navigation) private var navigation
  @DynamicInjected(\.sheet) private var sheet

  private static let log = Log.as(LogSubsystem.EpisodesView.list)

  @State private var viewModel: EpisodesListViewModel

  init(viewModel: EpisodesListViewModel) {
    self.viewModel = viewModel
  }

  var body: some View {
    // Anchor the search field's inset to a stable container so swapping the
    // loading/empty/list content beneath it doesn't drop its keyboard focus.
    VStack(spacing: 0) {
      episodesView
        .motionAnimation(.default, value: viewModel.episodeList.filteredEntries)
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      VStack(spacing: 8) {
        LucideListHeader(icon: viewModel.icon, title: viewModel.title)
        SearchBar(
          text: $viewModel.filterDebouncer.currentValue,
          prompt: "Filter episodes",
          searchIcon: .search
        )
        .listMargins()
      }
      .padding(.top, 4)
    }
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarLeading) {
        AppIcon.settings.labelButton("Edit Smart List") {
          sheet(id: "smart-list-editor-\(viewModel.smartListID)") {
            SmartListEditorView(
              viewModel: SmartListEditorViewModel(
                mode: .edit(viewModel.smartListID),
                title: viewModel.title,
                filter: viewModel.smartListFilter,
                showUnreadBadge: viewModel.showUnreadBadge,
                alwaysShowPodcastImage: viewModel.alwaysShowPodcastImage,
                icon: viewModel.icon
              )
            )
          }
        }
      }
      sortableEpisodesToolbarItems(viewModel: viewModel)
      selectableEpisodesToolbarItems(viewModel: viewModel)
    }
    .toolbarRole(.editor)
    .motionAnimation(.default, value: viewModel.episodeList.isSelecting)
    .task(viewModel.observeSmartList)
    .task(id: viewModel.displayObservationKey, viewModel.startDisplayObservation)
    .onDisappear { viewModel.disappear() }
  }

  @ViewBuilder
  private var episodesView: some View {
    switch viewModel.loadingState {
    case .neverLoaded, .loading:
      loadingView(message: "Loading episodes…")
    case .loaded:
      if viewModel.episodeList.filteredEntries.isEmpty {
        emptyEpisodesMessage
      } else {
        listView
      }
    case .failed:
      failureMessage
    }
  }

  private var listView: some View {
    List(viewModel.episodeList.filteredEntries) { podcastEpisode in
      let highlight =
        viewModel.showUnreadBadge && podcastEpisode.id > viewModel.lastSeenEpisodeId
      NavigationLink(
        value: Navigation.Destination.listedEpisode(ListedEpisode(podcastEpisode)),
        label: {
          EpisodeListView(
            episode: podcastEpisode,
            alwaysShowPodcastImage: viewModel.alwaysShowPodcastImage,
            isSelecting: viewModel.episodeList.isSelecting,
            isSelected: $viewModel.episodeList.isSelected[podcastEpisode.id]
          )
          .listRowSeparator()
        }
      )
      .listRowBackground(
        Color.accentColor
          .opacity(highlight ? 0.25 : 0)
          .padding(.vertical, 3)
      )
      .listRow()
      .episodeSwipeActions(viewModel: viewModel, episode: podcastEpisode)
      .episodeContextMenu(viewModel: viewModel, episode: podcastEpisode)
    }
    .contentMargins(.top, 8, for: .scrollContent)
  }

  private func loadingView(message: String) -> some View {
    VStack {
      ProgressView(message)
        .foregroundStyle(.muted)
        .padding()
      Spacer()
    }
  }

  private var emptyEpisodesMessage: some View {
    VStack {
      Text(emptyEpisodesMessageText)
        .foregroundStyle(.muted)
        .padding()
      Spacer()
    }
  }

  private var emptyEpisodesMessageText: String {
    switch viewModel.currentSortMethod {
    case .recommendationScore:
      return "No episodes have recommendation scores for these filters."
    default:
      return "No episodes match the filters."
    }
  }

  private var failureMessage: some View {
    VStack {
      Text("Couldn't load episodes.")
        .foregroundStyle(.muted)
        .padding()
      Spacer()
    }
  }
}
