// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import SwiftUI
import Tagged

struct PlayBar: View {
  @Environment(\.tabViewBottomAccessoryPlacement) var placement
  @DynamicInjected(\.navigation) private var navigation

  private let spacing: CGFloat = 12

  private let viewModel: PlayBarViewModel

  init(viewModel: PlayBarViewModel) {
    self.viewModel = viewModel
  }

  var body: some View {
    Group {
      if viewModel.isLoading {
        loadingPlayBar
      } else if viewModel.isStopped {
        stoppedPlayBar
      } else if placement == .expanded {
        expandedPlayBar
      } else {
        inlinePlayBar
      }
    }
    // The tab view gives its accessory the same height at every text size, so larger text is cut off.
    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
  }

  // MARK: - Loading PlayBar

  private var loadingPlayBar: some View {
    HStack(spacing: spacing) {
      ProgressView()
        .progressViewStyle(CircularProgressViewStyle(tint: .primary))
        .scaleEffect(0.8)

      Text("Loading \(viewModel.loadingEpisodeTitle)")
        .foregroundColor(.primary)
        .lineLimit(1)

      Spacer()
    }
    .padding(.horizontal, spacing)
  }

  // MARK: - Stopped PlayBar

  private var stoppedPlayBar: some View {
    HStack(spacing: spacing) {
      AppIcon.noEpisodeSelected.label
        .lineLimit(1)
        .minimumScaleFactor(0.5)

      Spacer()
    }
    .padding(.horizontal, spacing * 2)
  }

  // MARK: - Inline PlayBar

  private var inlinePlayBar: some View {
    HStack {
      playbackControls
    }
    .padding(.horizontal, spacing)
  }

  // MARK: - Expanded PlayBar

  private var expandedPlayBar: some View {
    HStack {
      Button(
        action: navigation.presentOnDeckEpisodeDetail,
        label: { episodeThumbnail }
      )

      Spacer()

      playbackControls

      Spacer()

      AppIcon.expandUp
        .imageButton {
          navigation.presentPlayBarSheet(viewModel: viewModel)
        }
    }
    .padding(.horizontal, spacing * 2)
  }

  // MARK: - Shared Components

  private var episodeThumbnail: some View {
    SquareImage(
      image: viewModel.episodeImage,
      placeholderIcon: .audioPlaceholder
    )
    .padding(.vertical, 4)
  }

  @ViewBuilder
  private var playbackControls: some View {
    Spacer()

    SeekBackwardButton(action: viewModel.seekBackward)
      .font(.title2)

    Spacer()

    PlayPauseButton(action: viewModel.playOrPause)
      .font(.title)

    Spacer()

    SeekForwardButton(action: viewModel.seekForward)
      .font(.title2)

    Spacer()
  }

}
