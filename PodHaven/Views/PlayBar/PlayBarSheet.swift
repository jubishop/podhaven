// Copyright Justin Bishop, 2025

import CoreMedia
import FactoryKit
import Logging
import PodHavenData
import PodHavenKit
import SwiftUI
import UIKit

struct PlayBarSheet: View {
  @DynamicInjected(\.sharedState) private var sharedState

  nonisolated private static let sheetSpace = "PlayBarSheet"

  private let spacing: CGFloat = 12

  @Bindable var viewModel: PlayBarViewModel
  @Environment(\.colorScheme) private var colorScheme
  @State private var containerWidth: CGFloat = 1
  @State private var isShowingSpeedPopover = false
  @State private var compactDetent = PresentationDetent.medium
  @State private var openingHeight: CGFloat?
  @State private var selectedDetent = PresentationDetent.medium
  @State private var sheetFit: SheetFit?

  init(viewModel: PlayBarViewModel) {
    self.viewModel = viewModel
  }

  var body: some View {
    viewModel.withDependencies {
      ZStack {
        sheetArtwork

        VStack(spacing: spacing) {
          ViewThatFits(in: .horizontal) {
            topBar(spacing: spacing)
              .padding(.horizontal, spacing)
            topBar(spacing: spacing / 2)
          }
          .padding(.top, spacing)

          if selectedDetent == .large, let transcript = viewModel.transcript {
            PlayBarTranscriptView(
              transcript: transcript,
              currentTime: viewModel.sliderValue
            )
            .padding(.horizontal, spacing)
            .transition(.opacity)
          } else {
            Spacer()
          }

          HStack {
            playbackMetaControls
          }
          .padding(.horizontal, spacing)

          HStack {
            Spacer()

            playbackControls

            Spacer()
          }
          // Reduce Motion keeps this animation: motionTransition turns its scale into a crossfade.
          .animation(.easeInOut(duration: 0.2), value: viewModel.undoSeekDirection)

          progressBar
            .padding(.horizontal, spacing)
        }
        .padding(.horizontal, spacing)
        .onGeometryChange(for: CGFloat.self) { proxy in
          proxy.size.width
        } action: { newWidth in
          containerWidth = newWidth
        }
        .onGeometryChange(for: SheetFit.self) { proxy in
          SheetFit(
            controlsHeight: proxy.size.height,
            sheetHeight: proxy.bounds(of: .named(Self.sheetSpace))?.height ?? 0
          )
        } action: { fit in
          sheetFit = fit
        }
        .motionAnimation(.easeInOut(duration: 0.25), value: selectedDetent)
      }
      .frame(minHeight: 0, maxHeight: .infinity)
      .coordinateSpace(.named(Self.sheetSpace))
      .presentationDetents(availableDetents, selection: $selectedDetent)
      .presentationDragIndicator(viewModel.canExpandTranscript ? .visible : .automatic)
      .task(id: sheetFit) {
        await growCompactDetent()
      }
      .task(id: sharedState.onDeck?.id) {
        await viewModel.observeTranscriptionCheckpoint()
      }
      .task(id: sharedState.onDeck?.id) {
        await viewModel.observeTranscript()
      }
      .onChange(of: viewModel.canExpandTranscript) { _, canExpandTranscript in
        guard !canExpandTranscript else { return }
        selectedDetent = compactDetent
      }
    }
  }

  private var availableDetents: Set<PresentationDetent> {
    if viewModel.canExpandTranscript || selectedDetent == .large {
      return [compactDetent, .large]
    }
    return [compactDetent]
  }

  // Large text can need more than half the screen to show every control. Folding an iPhone shortens
  // the sheet for a moment, so a sheet shorter than it opened grows only once its height settles.
  private func growCompactDetent() async {
    guard let sheetFit, selectedDetent != .large, sheetFit.sheetHeight > 0 else { return }
    let openingHeight = openingHeight ?? sheetFit.sheetHeight
    self.openingHeight = openingHeight
    guard sheetFit.overflows else { return }
    if sheetFit.sheetHeight < openingHeight {
      await viewModel.waitForSheetToSettle()
      guard !Task.isCancelled, selectedDetent != .large else { return }
    }
    compactDetent = .height(sheetFit.controlsHeight)
    selectedDetent = compactDetent
  }

  private func topBar(spacing: CGFloat) -> some View {
    HStack(spacing: spacing) {
      if viewModel.canExpandTranscript {
        topBarButtonStyle(transcriptDetentButton)
      }

      Spacer(minLength: 0)

      if let onDeck = sharedState.onDeck {
        topBarButtonStyle(ShareEpisodeButton(episode: onDeck))
        if viewModel.isTranscriptionAvailable {
          topBarButtonStyle(
            TranscriptionToolbarButton(
              status: viewModel.transcriptionStatus,
              transcribe: viewModel.transcribe,
              pause: viewModel.pauseTranscription
            )
          )
        }
        topBarButtonStyle(ratingMenu(rating: onDeck.rating))
      }
    }
  }

  private var transcriptDetentButton: some View {
    AppIcon.expandUp
      .imageButton {
        selectedDetent = selectedDetent == .large ? compactDetent : .large
      }
      .rotationEffect(selectedDetent == .large ? .degrees(180) : .zero)
  }

  @ViewBuilder
  private var sheetArtwork: some View {
    GeometryReader { geometry in
      if let image = viewModel.episodeImage {
        Image(uiImage: image)
          .resizable()
          .scaledToFill()
          .frame(width: geometry.size.width, height: geometry.size.height)
          .clipped()
      } else {
        (colorScheme == .dark ? Color.black : Color.white)
          .overlay(alignment: .top) {
            AppIcon.audioPlaceholder.image
              .font(.system(size: spacing * 12))
              .padding(.top, spacing * 4)
          }
      }
    }
    .ignoresSafeArea()
  }

  private var stopAfterEpisodeButton: some View {
    let icon: AppIcon =
      sharedState.stopAfterCurrentEpisode ? .stopAfterEpisodeOn : .stopAfterEpisode
    return icon.imageButton { viewModel.toggleStopAfterCurrentEpisode() }
  }

  @ViewBuilder
  private func ratingMenu(rating: EpisodeRating?) -> some View {
    let ratingIcon = AppIcon.rating(for: rating)
    Menu {
      ratingMenuButtons(showClear: rating != nil, rate: viewModel.rate)
    } label: {
      ratingIcon.image
    }
    .accessibilityIdentifier(AppIcon.rateEpisode.text)
  }

  private func topBarButtonStyle<V: View>(_ content: V) -> some View {
    content
      .menuStyle(PlaybackTopBarMenuStyle(spacing: spacing))
      .buttonStyle(PlaybackTopBarButtonStyle(spacing: spacing))
      .disabled(isShowingSpeedPopover)
  }

  private func metaButtonStyle<V: View>(_ content: V) -> some View {
    content
      .menuStyle(PlaybackMetaMenuStyle(spacing: spacing))
      .buttonStyle(PlaybackMetaButtonStyle(spacing: spacing))
  }

  @ViewBuilder
  private var finishOrJumpButton: some View {
    if viewModel.canJumpToMaxPlayback {
      AppIcon.jumpToMaxPosition.imageButton { viewModel.jumpToMaxPlayback() }
    } else {
      AppIcon.finishEpisode.imageButton { viewModel.finishEpisode() }
    }
  }

  @ViewBuilder
  private var playbackMetaControls: some View {
    // With chapters present, give speed/finish/sleep their own row above the
    // centered chapter controls so the row doesn't crowd.
    if viewModel.hasChapters {
      VStack(spacing: spacing) {
        metaControlsRow
        chapterControls
      }
    } else {
      metaControlsRow
    }
  }

  private var metaControlsRow: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: spacing / 2) {
        listeningControls
        Spacer()
        endingControls
      }
      VStack(spacing: spacing) {
        listeningControls
        endingControls
      }
    }
  }

  private var listeningControls: some View {
    HStack(spacing: spacing / 2) {
      metaButtonStyle(
        PlaybackSpeedButton(
          rate: viewModel.playbackRate,
          isShowingPopover: $isShowingSpeedPopover,
          containerWidth: containerWidth
        )
      )
      metaButtonStyle(
        SilenceModeMenu(mode: viewModel.silenceMode, select: viewModel.selectSilenceMode)
      )
      .disabled(isShowingSpeedPopover)
      metaButtonStyle(
        QuietAudioProtectionMenu(
          mode: viewModel.quietAudioProtection,
          select: viewModel.selectQuietAudioProtection
        )
      )
      .disabled(isShowingSpeedPopover)
    }
  }

  private var endingControls: some View {
    HStack(spacing: spacing) {
      metaButtonStyle(finishOrJumpButton)
      metaButtonStyle(stopAfterEpisodeButton)
    }
    .disabled(isShowingSpeedPopover)
  }

  private var chapterControls: some View {
    HStack(spacing: spacing * 3) {
      metaButtonStyle(
        AppIcon.previousChapter
          .imageButton {
            viewModel.goToPreviousChapter()
          }
      )
      .disabled(isShowingSpeedPopover)

      metaButtonStyle(
        AppIcon.nextChapter
          .imageButton {
            viewModel.goToNextChapter()
          }
      )
      .disabled(isShowingSpeedPopover || !viewModel.canGoToNextChapter)
    }
  }

  private func playbackButtonStyle<V: View>(_ content: V, font: Font = .title2) -> some View {
    content
      .font(font)
      .padding(spacing / 2)
      .modifier(PlayerGlass(shape: .capsule))
      .disabled(isShowingSpeedPopover)
      .motionTransition(.scale.combined(with: .opacity))
  }

  @ViewBuilder
  private var playbackControls: some View {
    Spacer()

    if viewModel.undoSeekDirection == .backward {
      playbackButtonStyle(AppIcon.undoSeekBackward.imageButton(action: viewModel.undoSeek))
    } else {
      playbackButtonStyle(SeekBackwardButton(action: viewModel.seekBackward))
    }

    Spacer()

    playbackButtonStyle(PlayPauseButton(action: viewModel.playOrPause), font: .title)

    Spacer()

    if viewModel.undoSeekDirection == .forward {
      playbackButtonStyle(AppIcon.undoSeekForward.imageButton(action: viewModel.undoSeek))
    } else {
      playbackButtonStyle(SeekForwardButton(action: viewModel.seekForward))
    }

    Spacer()
  }

  @ViewBuilder
  private var progressBar: some View {
    let progressAnimationDuration: Double = 0.15
    let progressDragScale: Double = 1.1

    VStack(spacing: 2) {
      ProgressBar(
        value: $viewModel.sliderValue,
        isDragging: $viewModel.isDragging,
        range: 0...viewModel.duration.seconds,
        animationDuration: progressAnimationDuration,
        tickMarks: viewModel.chapterPositions,
        maxPlaybackTime: viewModel.canJumpToMaxPlayback ? viewModel.maxPlaybackTime : nil
      )

      HStack {
        Text(viewModel.sliderValue.playbackTimeFormat)
          .font(.caption2)
          .lineLimit(1)
          .minimumScaleFactor(0.5)
          .fixedSize(horizontal: false, vertical: true)
          .foregroundColor(.primary)
          .scaleEffect(viewModel.isDragging ? progressDragScale : 1.0)
          .motionAnimation(
            .easeInOut(duration: progressAnimationDuration),
            value: viewModel.isDragging
          )

        Spacer()

        Text((viewModel.sliderValue - viewModel.duration.seconds).playbackTimeFormat)
          .font(.caption2)
          .lineLimit(1)
          .minimumScaleFactor(0.5)
          .fixedSize(horizontal: false, vertical: true)
          .foregroundColor(.primary)
          .scaleEffect(viewModel.isDragging ? progressDragScale : 1.0)
          .motionAnimation(
            .easeInOut(duration: progressAnimationDuration),
            value: viewModel.isDragging
          )
      }
    }
    .padding(spacing)
    .modifier(PlayerGlass(shape: .rect(cornerRadius: viewModel.isDragging ? 12 : 8)))
    .background(
      (colorScheme == .dark ? Color.black : Color.white).opacity(0.2),
      in: .rect(cornerRadius: viewModel.isDragging ? 12 : 8)
    )
  }
}

private struct PlayerGlass<GlassShape: Shape>: ViewModifier {
  @Environment(\.colorScheme) private var colorScheme

  let shape: GlassShape

  // Dark mode's white text needs darker glass than the system's over light or vivid artwork.
  private var tint: Color? { colorScheme == .dark ? .black.opacity(0.45) : nil }

  func body(content: Content) -> some View {
    content
      .environment(\.appIconBackdrop, .playerGlass)
      .glassEffect(.regular.tint(tint).interactive(), in: shape)
  }
}

private struct SheetFit: Equatable {
  let controlsHeight: CGFloat
  let sheetHeight: CGFloat

  // Controls that fill the sheet can measure a rounding error taller than it.
  var overflows: Bool { controlsHeight > sheetHeight + 1 }
}

private struct PlaybackTopBarButtonStyle: ButtonStyle {
  let spacing: CGFloat

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .modifier(PlaybackTopBarLabelStyle(spacing: spacing))
      .opacity(configuration.isPressed ? 0.6 : 1)
  }
}

private struct PlaybackTopBarMenuStyle: MenuStyle {
  let spacing: CGFloat

  func makeBody(configuration: Configuration) -> some View {
    Menu(configuration)
      .buttonStyle(.plain)
      .modifier(PlaybackTopBarLabelStyle(spacing: spacing))
  }
}

private struct PlaybackTopBarLabelStyle: ViewModifier {
  let spacing: CGFloat
  @ScaledMetric(relativeTo: .title3) private var labelHeight: CGFloat = 28

  func body(content: Content) -> some View {
    content
      .font(.title3)
      .frame(height: labelHeight)
      .padding(spacing / 2)
      .frame(minWidth: 44, minHeight: 44)
      .fixedSize()
      .modifier(PlayerGlass(shape: .capsule))
      .contentShape(.rect)
  }
}

private struct PlaybackMetaButtonStyle: ButtonStyle {
  let spacing: CGFloat

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .modifier(PlaybackMetaLabelStyle(spacing: spacing))
      .opacity(configuration.isPressed ? 0.6 : 1)
  }
}

private struct PlaybackMetaMenuStyle: MenuStyle {
  let spacing: CGFloat

  func makeBody(configuration: Configuration) -> some View {
    Menu(configuration)
      .buttonStyle(.plain)
      .modifier(PlaybackMetaLabelStyle(spacing: spacing))
  }
}

private struct PlaybackMetaLabelStyle: ViewModifier {
  let spacing: CGFloat
  @ScaledMetric(relativeTo: .callout) private var labelHeight: CGFloat = 20

  func body(content: Content) -> some View {
    content
      .font(.callout)
      .fontWeight(.semibold)
      .fontDesign(.rounded)
      .foregroundStyle(.tint)
      .frame(height: labelHeight)
      .padding(.horizontal, spacing)
      .padding(.vertical, spacing / 2)
      .modifier(PlayerGlass(shape: .capsule))
      .frame(minWidth: 44, minHeight: 44)
      .fixedSize()
      .contentShape(.rect)
  }
}
