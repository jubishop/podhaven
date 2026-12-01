// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import GRDB
import IdentifiedCollections
import Logging
import SwiftUI

struct PodcastsListView: View {
  @DynamicInjected(\.alert) private var alert
  @DynamicInjected(\.navigation) private var navigation

  @State private var viewModel: PodcastsListViewModel

  private static let log = Log.as(LogSubsystem.PodcastsView.list)

  init(viewModel: PodcastsListViewModel) {
    self.viewModel = viewModel
  }

  var body: some View {
    // Anchor the search field's inset to a stable container so swapping the
    // loading/empty/list content beneath it doesn't drop its keyboard focus.
    VStack(spacing: 0) {
      podcastsView
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      VStack(spacing: 8) {
        LucideListHeader(icon: viewModel.icon, title: viewModel.title)
        SearchBar(
          // Mutate entryFilter in place rather than via `$viewModel.podcastList.entryFilter`:
          // the key-path binding's write-back re-assigns the observed `podcastList` on every
          // edit, re-rendering this view mid-tap and swallowing the clear button's reset + defocus.
          text: Binding(
            get: { viewModel.podcastList.entryFilter },
            set: { viewModel.podcastList.entryFilter = $0 }
          ),
          prompt: "Filter podcasts",
          searchIcon: .search
        )
        .padding(.horizontal)
      }
      .padding(.top, 4)
    }
    .navigationBarTitleDisplayMode(.inline)
    .refreshable {
      do {
        try await viewModel.refreshPodcasts()
      } catch {
        Self.log.caughtError(
          "refreshable: failed to refresh podcast list '\(viewModel.title)'",
          error
        )
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
    .toolbar { toolbar }
    .toolbarRole(.editor)
    .task(viewModel.execute)
  }

  // MARK: - Toolbar

  @ToolbarContentBuilder
  private var toolbar: some ToolbarContent {
    ToolbarItem(placement: .topBarLeading) {
      (viewModel.displayMode == .grid ? AppIcon.list : AppIcon.grid)
        .labelButton {
          viewModel.toggleDisplayMode()
        }
    }
    sortablePodcastsToolbarItems(viewModel: viewModel)
    selectablePodcastsToolbarItems(viewModel: viewModel)
  }

  // MARK: - Grid & List

  @ViewBuilder
  private var podcastsView: some View {
    switch viewModel.loadingState {
    case .loading:
      loadingView
    case .loaded:
      if viewModel.podcastList.filteredEntries.isEmpty {
        noPodcastsMessage
      } else {
        podcastList
          .motionAnimation(.default, value: viewModel.podcastList.filteredEntries)
          .motionAnimation(.default, value: viewModel.podcastList.isSelecting)
      }
    case .failed:
      failureMessage
    }
  }

  @ViewBuilder
  private var podcastList: some View {
    switch viewModel.displayMode {
    case .grid:
      gridView
    case .list:
      listView
    }
  }

  private var gridView: some View {
    ScrollView {
      ItemGrid(items: viewModel.podcastList.filteredEntries) { podcastWithEpisodeMetadata in
        NavigationLink(
          value: Navigation.Destination.listedPodcast(
            ListedPodcast(saved: podcastWithEpisodeMetadata.podcast)
          ),
          label: {
            PodcastGridView(
              podcast: podcastWithEpisodeMetadata.podcast,
              isSelecting: viewModel.podcastList.isSelecting,
              isSelected: $viewModel.podcastList.isSelected[podcastWithEpisodeMetadata.id]
            )
            .podcastContextMenu(
              viewModel: viewModel,
              podcastWithMetadata: podcastWithEpisodeMetadata
            )
          }
        )
        .buttonStyle(.plain)
      }
      .padding()
    }
  }

  private var listView: some View {
    List {
      ForEach(viewModel.podcastList.filteredEntries) { podcastWithEpisodeMetadata in
        NavigationLink(
          value: Navigation.Destination.listedPodcast(
            ListedPodcast(saved: podcastWithEpisodeMetadata.podcast)
          ),
          label: {
            PodcastListView(
              podcastWithMetadata: podcastWithEpisodeMetadata,
              isSelecting: viewModel.podcastList.isSelecting,
              isSelected: $viewModel.podcastList.isSelected[podcastWithEpisodeMetadata.id]
            )
            .listRowSeparator()
            .podcastSwipeActions(
              viewModel: viewModel,
              podcast: podcastWithEpisodeMetadata.podcast
            )
            .podcastContextMenu(
              viewModel: viewModel,
              podcastWithMetadata: podcastWithEpisodeMetadata
            )
          }
        )
        .listRow()
      }
    }
    .contentMargins(.top, 8, for: .scrollContent)
  }

  // MARK: - Reusable Views

  private var loadingView: some View {
    VStack {
      ProgressView("Loading podcasts...")
        .foregroundColor(.secondary)
        .padding()
      Spacer()
    }
  }

  private var noPodcastsMessage: some View {
    VStack {
      Text("No podcasts match the filters.")
        .foregroundColor(.secondary)
        .padding()
      Spacer()
    }
  }

  private var failureMessage: some View {
    VStack {
      Text("Couldn't load podcasts.")
        .foregroundColor(.secondary)
        .padding()
      Spacer()
    }
  }
}

// MARK: - Preview

#if DEBUG
#Preview("My Podcasts") {
  @Previewable @State var path: [String] = []

  NavigationStack(path: $path) {
    Button("Go to My Podcasts") {
      path = ["podcasts"]
    }
    .navigationDestination(for: String.self) { _ in
      PodcastsListView(
        viewModel: PodcastsListViewModel(
          title: "My Podcasts"
        )
      )
    }
  }
  .preview()
  .task {
    do {
      let repo = Container.shared.repo()
      let allThumbnails = PreviewBundle.loadAllThumbnails()

      // Create sample podcasts with episodes
      var queueOrder = 0
      for i in 0..<24 {
        let podcast = try Create.unsavedPodcast(
          title: "Podcast \(i + 1)",
          image: allThumbnails.randomElement()!.value.url,
          subscriptionDate: i < 5 ? Date().addingTimeInterval(-86400 * Double(i)) : nil
        )

        // Create episodes for this podcast with varying dates
        var episodes = IdentifiedArrayOf<UnsavedEpisode>()
        for j in 0..<(3...8).randomElement()! {
          let episode = try Create.unsavedEpisode(
            pubDate: Date().addingTimeInterval(-3600 * 24 * Double(i * 7 + j)),
            duration: CMTime.seconds(Double.random(in: 1800...4500)),
            currentTime: j % 2 == 0 ? CMTime.seconds(Double.random(in: 60...300)) : nil,
            queueOrder: j % 2 == 0
              ? {
                let current = queueOrder
                queueOrder += 1
                return current
              }() : nil,
            cachedFilename: j % 2 == 0 ? "cached_\(i)_\(j).mp3" : nil
          )
          episodes.append(episode)
        }

        _ = try await repo.insertSeries(
          UnsavedPodcastSeries(unsavedPodcast: podcast, unsavedEpisodes: episodes)
        )
      }

      path = ["podcasts"]
    } catch {
      print("Preview error: \(error)")
    }
  }
}

#Preview("Load Failure") {
  NavigationStack {
    PodcastsListView(
      viewModel: PodcastsListViewModel(
        title: "My Podcasts",
        // An unknown column makes the podcast observation fail.
        filter: { $0.filter(sql: "missing_column = 1") }
      )
    )
  }
  .preview()
}
#endif
