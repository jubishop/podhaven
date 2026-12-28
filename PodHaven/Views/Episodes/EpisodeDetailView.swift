// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import NukeUI
import SwiftUI

struct EpisodeDetailView: View {
  private static let wideArtworkSize: CGFloat = 200
  // Leaves room for the title beside the artwork. A sheet this wide still has a compact width
  // class, so that can't decide.
  private static let minWideWidth: CGFloat = 600

  @DynamicInjected(\.alert) private var alert
  @Environment(\.colorScheme) private var colorScheme

  @State private var showingImageOverlay = false
  @State private var viewModel: EpisodeDetailViewModel

  init(viewModel: EpisodeDetailViewModel) {
    self.viewModel = viewModel
  }

  var body: some View {
    GeometryReader { geometry in
      let isWide = geometry.size.width >= Self.minWideWidth
      ScrollView {
        VStack(spacing: 16) {
          Group {
            if isWide {
              wideHeaderView
            } else {
              stackedHeaderView
            }
          }
          .frame(maxWidth: .infinity)

          Divider()

          if let displayedScore = viewModel.displayedScore {
            switch displayedScore {
            case .recommendation(let score):
              recommendationSection(score: score)
            case .similarity(let value):
              similaritySection(value: value)
            case .pending:
              pendingSection
            }

            Divider()
          }

          if !isWide {
            metadataRow

            Divider()
          }

          if viewModel.episode.isSaved {
            TagsView(
              tags: viewModel.tags,
              allTags: Container.shared.sharedState().tags,
              onAdd: viewModel.addTag,
              onRemove: viewModel.removeTag
            )

            Divider()
          }

          textContentView
        }
        .padding()
      }
    }
    .toolbar { toolbar }
    .toolbarRole(.editor)
    .onAppear { viewModel.appear() }
    .onDisappear { viewModel.disappear() }
    .overlay {
      if showingImageOverlay {
        fullScreenImageOverlay
      }
    }
  }

  // MARK: - Toolbar

  @ToolbarContentBuilder
  private var toolbar: some ToolbarContent {
    ToolbarItem(placement: .topBarLeading) {
      Menu {
        if viewModel.isPlaying {
          AppIcon.pauseButton.labelButton {
            viewModel.pause()
          }
        } else {
          AppIcon.playNow.labelButton {
            viewModel.playNow()
          }
        }

        if viewModel.episode.queued {
          AppIcon.removeFromQueue.labelButton {
            viewModel.removeFromQueue()
          }

          if !viewModel.atTopOfQueue {
            AppIcon.moveToTop.labelButton {
              viewModel.addToTopOfQueue()
            }
          }

          if !viewModel.atBottomOfQueue {
            AppIcon.moveToBottom.labelButton {
              viewModel.appendToQueue()
            }
          }
        } else {
          AppIcon.queueAtTop.labelButton {
            viewModel.addToTopOfQueue()
          }

          AppIcon.queueAtBottom.labelButton {
            viewModel.appendToQueue()
          }
        }

        switch viewModel.episode.cacheStatus {
        case .caching:
          if viewModel.canClearCache {
            AppIcon.cancelEpisodeDownload.labelButton {
              viewModel.uncacheEpisode()
            }
          }
        case .cached:
          if viewModel.canClearCache {
            AppIcon.uncacheEpisode.labelButton {
              viewModel.uncacheEpisode()
            }
          }
        case .uncached:
          AppIcon.cacheEpisode.labelButton {
            viewModel.cacheEpisode()
          }
        }

        if viewModel.episode.saveInCache {
          AppIcon.unsaveEpisodeFromCache.labelButton {
            viewModel.unsaveEpisodeFromCache()
          }
        } else {
          AppIcon.saveEpisodeInCache.labelButton {
            viewModel.saveEpisodeInCache()
          }
        }

        if !viewModel.episode.finished {
          AppIcon.markEpisodeFinished.labelButton {
            viewModel.markFinished()
          }
        }
      } label: {
        (viewModel.isPlaying ? AppIcon.pauseButton : AppIcon.playButton).image
      }
      .tint(
        (viewModel.isPlaying ? AppIcon.pauseButton : AppIcon.playButton).color(for: colorScheme)
      )
    }

    ToolbarItem(placement: .primaryAction) {
      ShareEpisodeButton(episode: viewModel.episode)
    }

    if viewModel.isTranscriptionAvailable {
      ToolbarItem(placement: .primaryAction) {
        TranscriptionToolbarButton(
          status: viewModel.transcriptionStatus,
          transcribe: viewModel.transcribe,
          pause: viewModel.pauseTranscription
        )
      }
    }

    ToolbarItem(placement: .primaryAction) {
      Menu {
        ratingMenuButtons(showClear: viewModel.episode.rating != nil, rate: viewModel.rate)
      } label: {
        AppIcon.rating(for: viewModel.episode.rating).image
      }
      .tint(AppIcon.rating(for: viewModel.episode.rating).color(for: colorScheme))
    }
  }

  // MARK: - Header

  private var stackedHeaderView: some View {
    VStack(alignment: .center, spacing: 16) {
      HStack(spacing: 16) {
        Spacer()

        GeometryReader { geometry in
          artwork(size: geometry.size.width)
        }
        .aspectRatio(1, contentMode: .fit)

        Spacer()
          .overlay(alignment: .leading) {
            statusIcons
          }
      }
      .padding(.horizontal, 42)

      titleText
      podcastButton
    }
    .multilineTextAlignment(.center)
  }

  private var wideHeaderView: some View {
    HStack(alignment: .top, spacing: 16) {
      artwork(size: Self.wideArtworkSize)

      statusIcons
        .frame(height: Self.wideArtworkSize)

      VStack(alignment: .leading, spacing: 16) {
        titleText
        podcastButton

        Spacer(minLength: 0)

        metadataRow
      }
      .multilineTextAlignment(.leading)
      .frame(maxWidth: .infinity, minHeight: Self.wideArtworkSize, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func artwork(size: CGFloat) -> some View {
    SquareImage(
      image: viewModel.episode.image,
      cornerRadius: 16,
      size: size
    )
    .onTapGesture {
      showingImageOverlay = true
    }
  }

  private var statusIcons: some View {
    StatusIconColumn(
      episode: viewModel.episode,
      iconSpacing: 48,
      iconSize: 28
    )
  }

  private var titleText: some View {
    HTMLText(viewModel.episode.title)
      .font(.title2)
  }

  private var podcastButton: some View {
    Button(action: {
      viewModel.showPodcast()
    }) {
      Text(viewModel.episode.podcastTitle)
        .font(.headline)
        .foregroundColor(.accentColor)
        .underline()
    }
    .buttonStyle(PlainButtonStyle())
  }

  // MARK: - Recommendation

  private func recommendationSection(score: RecommendationScore) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        AppIcon.recommendation.label
        Spacer()
        Text(recommendationScoreText(score.value))
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }
      .font(.headline)

      if !score.reasons.isEmpty {
        FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
          ForEach(score.reasons.orderedMembers, id: \.self) { reason in
            AppIcon.recommendationReason(for: reason).label
              .font(.subheadline)
              .padding(.horizontal, 10)
              .padding(.vertical, 6)
              .background(Color.secondary.opacity(0.12))
              .clipShape(Capsule())
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func recommendationScoreText(_ value: Float) -> String {
    let clamped = max(0, min(1, value))
    return "\(Int((clamped * 100).rounded()))%"
  }

  private var pendingSection: some View {
    HStack(spacing: 8) {
      AppIcon.recommendation.label
      Spacer()
      Text("Pending")
        .foregroundStyle(.secondary)
    }
    .font(.headline)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func similaritySection(value: Float) -> some View {
    HStack(spacing: 8) {
      AppIcon.similarityScore.label
      Spacer()
      Text(recommendationScoreText(value))
        .monospacedDigit()
        .foregroundStyle(.secondary)
    }
    .font(.headline)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  // MARK: - Metadata Row

  var metadataRow: some View {
    HStack {
      DetailedMetadataItem(
        appIcon: .publishDate,
        value: viewModel.episode.pubDate.usShortWithTime
      )

      Spacer()

      DetailedMetadataItem(
        appIcon: .duration,
        value: viewModel.episode.duration.shortDescription
      )
    }
    .dynamicTypeSize(.small ... .xxxLarge)
  }

  // MARK: - Description and Transcription

  private var textContentView: some View {
    VStack(alignment: .leading, spacing: 16) {
      if viewModel.canShowTranscription {
        Picker(
          "Episode text",
          selection: Binding(
            get: { viewModel.selectedTextTab },
            set: { viewModel.selectTextTab($0) }
          )
        ) {
          Text("Description").tag(EpisodeDetailTextTab.description)
          Text("Transcription").tag(EpisodeDetailTextTab.transcript)
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: .infinity)

        switch viewModel.selectedTextTab {
        case .description:
          descriptionView
        case .transcript:
          transcriptionView
        }
      } else {
        descriptionView
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  var descriptionView: some View {
    VStack(alignment: .leading, spacing: 16) {
      if viewModel.episode.isLoaded,
        let description = viewModel.episode.description,
        !description.isEmpty
      {
        descriptionText
      }
    }
    .task(id: viewModel.episode.description) {
      await viewModel.prepareDescription(font: .body)
    }
  }

  private var descriptionText: some View {
    DescriptionText(blocks: viewModel.descriptionBlocks) { timestamp in
      alert(
        title: "Play from \(Timestamp.format(timestamp))?",
        "Start playback from this point."
      ) {
        Button("Play") { viewModel.playAt(timestamp: timestamp) }
        Button("Cancel", role: .cancel) {}
      }
    }
  }

  private var transcriptionView: some View {
    EpisodeDetailTranscriptView(viewModel: viewModel)
  }

  // MARK: - Full Screen Image Overlay

  private var fullScreenImageOverlay: some View {
    ZStack {
      Color.black
        .opacity(0.92)
        .ignoresSafeArea()

      PipelinedLazyImage(url: viewModel.episode.image) { state in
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
