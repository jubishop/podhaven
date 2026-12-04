// Copyright Justin Bishop, 2025

import FactoryKit
import Logging
import NukeUI
import SwiftUI
import Tagged

struct PodcastDetailView: View {
  @DynamicInjected(\.alert) private var alert
  @DynamicInjected(\.navigation) private var navigation

  @State private var showingImageOverlay = false
  @State private var viewModel: PodcastDetailViewModel

  nonisolated private static let log = Log.as(LogSubsystem.PodcastsView.detail)

  init(viewModel: PodcastDetailViewModel) {
    self.viewModel = viewModel
    Self.log.debug("PodcastDetailView init")
  }

  var body: some View {
    contentView
      .toolbar { toolbar }
      .toolbarRole(.editor)
      .motionAnimation(.default, value: viewModel.episodeList.isSelecting)
      .onAppear {
        Self.log.debug("PodcastDetailView appear")
        viewModel.appear()
      }
      .onDisappear {
        Self.log.debug("PodcastDetailView disappear")
        viewModel.disappear()
      }
      .overlay {
        if showingImageOverlay {
          fullScreenImageOverlay
        }
      }
  }

  private var contentView: some View {
    mainContent
      .safeAreaInset(edge: .top, spacing: 8) {
        headerView
          .padding()
          .glassEffect(in: RoundedRectangle(cornerRadius: 24))
          .padding(.horizontal)
          .dynamicTypeSize(.small ... .xxxLarge)
      }
  }

  @ViewBuilder
  private var mainContent: some View {
    if viewModel.displayingAboutSection {
      expandedAboutInfoView
        .padding(.bottom)
    } else {
      episodeListView
    }
  }

  // MARK: - Toolbar

  @ToolbarContentBuilder
  private var toolbar: some ToolbarContent {
    if viewModel.episodesLoaded
      && (!viewModel.episodeList.isSelecting || viewModel.displayingAboutSection)
    {
      ToolbarItem(placement: .topBarLeading) {
        Menu(
          content: {
            if viewModel.podcast.subscribed {
              AppIcon.unsubscribe.labelButton {
                viewModel.unsubscribe()
              }
            } else {
              AppIcon.subscribe.labelButton {
                viewModel.subscribe()
              }
            }

            Divider()

            if viewModel.saved {
              AppIcon.delete.labelButton {
                viewModel.delete()
              }
            }
          },
          label: {
            (viewModel.podcast.subscribed ? AppIcon.unsubscribe : AppIcon.subscribe).image
          }
        )
      }

      if viewModel.saved {
        ToolbarItem(placement: .topBarLeading) {
          AppIcon.settings
            .labelButton {
              viewModel.showSettings()
            }
            .buttonStyle(.plain)  // Necessary to keep button coloring after sheet is dismissed
        }
      }
    }

    if !viewModel.episodeList.isSelecting || viewModel.displayingAboutSection {
      if let shareURL = viewModel.shareURL {
        ToolbarItem(placement: .primaryAction) {
          ShareLink(
            item: shareURL,
            preview: viewModel.sharePreview,
            label: { AppIcon.sharePodcast.image }
          )
        }
      }
    }

    if !viewModel.displayingAboutSection {
      sortableEpisodesToolbarItems(viewModel: viewModel)
      selectableEpisodesToolbarItems(viewModel: viewModel)
    }
  }

  // MARK: - Header

  private var headerView: some View {
    HStack(alignment: .center, spacing: 16) {
      SquareImage(
        image: viewModel.podcast.image,
        cornerRadius: 12,
        size: 128
      )
      .onTapGesture {
        showingImageOverlay = true
      }

      VStack(alignment: .leading) {
        Text(viewModel.podcast.title)
          .font(.title2)
          .fontWeight(.bold)
          .lineLimit(3, reservesSpace: true)
          .multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, alignment: .topLeading)

        Spacer(minLength: 4)

        Button(
          action: {
            viewModel.displayingAboutSection.toggle()
            viewModel.episodeList.setSelecting(false)
          },
          label: {
            HStack(spacing: 6) {
              (viewModel.displayingAboutSection ? AppIcon.episodes : AppIcon.aboutInfo).image
              Text(viewModel.displayingAboutSection ? "Show Episodes" : "Show Details")
            }
            .font(.subheadline)
            .foregroundColor(.accentColor)
          }
        )
      }
      .frame(maxWidth: .infinity, minHeight: 128)
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  // MARK: - Episode List

  @ViewBuilder
  private var episodeListView: some View {
    switch viewModel.episodesState {
    case .loading:
      loadingEpisodesMessage
    case .loaded:
      episodeList
    case .empty:
      emptyPodcastMessage
    case .failed(let message):
      loadFailedMessage(message)
    }
  }

  @ViewBuilder
  private var episodeList: some View {
    VStack {
      if !viewModel.episodeList.filteredEntries.isEmpty {
        List(viewModel.episodeList.filteredEntries) { episode in
          NavigationLink(
            value: Navigation.Destination.listedEpisode(
              episode,
              similarityScore: viewModel.similarityScoreByMediaGUID[episode.mediaGUID]
            ),
            label: {
              EpisodeListView(
                episode: episode,
                isSelecting: viewModel.episodeList.isSelecting,
                isSelected: $viewModel.episodeList.isSelected[episode.id]
              )
              .listRowSeparator()
            }
          )
          .listRow()
          .episodeSwipeActions(viewModel: viewModel, episode: episode)
          .episodeContextMenu(viewModel: viewModel, episode: episode)
        }
        .contentMargins(.top, 8, for: .scrollContent)
      } else {
        noEpisodesMessage
      }
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      SearchBar(
        text: $viewModel.filterDebouncer.currentValue,
        prompt: "Filter episodes",
        searchIcon: .search
      )
      .padding(.top, 4)
      .padding(.horizontal)
    }
    .refreshable(action: viewModel.refreshSeries)
    .motionAnimation(.default, value: viewModel.episodeList.filteredEntries)
  }

  private var noEpisodesMessage: some View {
    VStack {
      Text("No episodes match the filters.")
        .foregroundColor(.secondary)
        .padding()
      Spacer()
    }
  }

  private var loadingEpisodesMessage: some View {
    VStack {
      ProgressView("Loading episodes...")
        .padding()
      Spacer()
    }
  }

  private var emptyPodcastMessage: some View {
    refreshableMessage {
      Text("This podcast has no episodes.")
    }
  }

  private func loadFailedMessage(_ message: String) -> some View {
    refreshableMessage {
      Text("Couldn't load episodes.")
      Text(message)
        .font(.footnote)
      Text("Pull down to try again.")
        .font(.footnote)
    }
  }

  // A scroll view, so pull-to-refresh reaches it and large text can scroll.
  private func refreshableMessage(@ViewBuilder content: () -> some View) -> some View {
    ScrollView {
      VStack(spacing: 8) {
        content()
      }
      .foregroundStyle(.secondary)
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .padding()
    }
    .refreshable(action: viewModel.refreshSeries)
  }

  // MARK: - Expanded About

  private var expandedAboutInfoView: some View {
    ScrollView {
      VStack(spacing: 16) {
        metadataRow
          .padding(.horizontal)

        Divider()
          .padding(.horizontal)

        if viewModel.saved {
          TagsView(
            tags: viewModel.tags,
            allTags: viewModel.allTags,
            onAdd: viewModel.addTag,
            onRemove: viewModel.removeTag
          )
          .padding(.horizontal)

          Divider()
            .padding(.horizontal)
        }

        VStack(alignment: .leading, spacing: 16) {
          Text(viewModel.podcast.title)
            .font(.headline)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)

          if let link = viewModel.podcast.link {
            Link(destination: link) {
              HStack(spacing: 16) {
                AppIcon.website.label
                AppIcon.externalLink.image
              }
            }
          }

          descriptionText
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
      }
    }
    .task(id: viewModel.podcast.description) {
      await viewModel.prepareDescription(font: .body)
    }
  }

  private var descriptionText: some View {
    DescriptionText(blocks: viewModel.descriptionBlocks)
  }

  var metadataRow: some View {
    HStack {
      if let mostRecentEpisodeDate = viewModel.mostRecentEpisodeDate {
        if let cadence = viewModel.resolvedFreshnessCadence {
          FreshnessMetadataItem(
            cadence: cadence,
            value: mostRecentEpisodeDate.usShortWithTime,
            style: .detailed
          )
        } else {
          DetailedMetadataItem(
            appIcon: .publishDate,
            value: mostRecentEpisodeDate.usShortWithTime
          )
        }
      }

      Spacer()

      DetailedMetadataItem(
        appIcon: .episodeCount,
        value: "\(viewModel.episodeList.allEntries.count)"
      )
    }
    .dynamicTypeSize(.small ... .xxxLarge)
  }

  // MARK: - Full Screen Image Overlay

  private var fullScreenImageOverlay: some View {
    ZStack {
      Color.black
        .opacity(0.92)
        .ignoresSafeArea()

      PipelinedLazyImage(url: viewModel.podcast.image) { state in
        if let image = state.image {
          image
            .resizable()
            .aspectRatio(contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .padding(4)
        } else {
          VStack(spacing: 16) {
            AppIcon.noImage.image
              .font(.largeTitle)
              .foregroundColor(.secondary)

            Text("Image unavailable")
              .font(.title)
              .foregroundColor(.secondary)

            Text("Tap to close")
              .font(.headline)
              .foregroundColor(.secondary)
          }
        }
      }
    }
    .onTapGesture {
      showingImageOverlay = false
    }
  }
}
