// Copyright Justin Bishop, 2026

import FactoryKit
import Logging
import PodHavenData
import PodHavenKit
import SwiftUI

struct TranscriptDecodeFailureView: View {
  let canTranscribeAgain: Bool
  let transcribe: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Transcript couldn't be read")
        .foregroundStyle(.danger)
      Text(
        canTranscribeAgain
          ? "Transcribe again to replace the unreadable transcript."
          : "On-device transcription isn't available to replace it."
      )
      .foregroundStyle(.muted)
      if canTranscribeAgain {
        AppIcon.transcribeEpisode
          .labelButton("Transcribe Again") {
            transcribe()
          }
          .buttonStyle(.bordered)
          .foregroundStyle(.accentText)
      }
    }
  }
}

struct EpisodeDetailTranscriptView: View {
  @ScaledMetric(relativeTo: .body) private var paragraphSpacing: CGFloat = 16
  @State private var showingDiscardProgressConfirmation = false
  @Bindable var viewModel: EpisodeDetailViewModel

  init(viewModel: EpisodeDetailViewModel) {
    self.viewModel = viewModel
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let provenance = viewModel.transcriptProvenance {
        Text(provenance.label)
          .font(.subheadline)
          .foregroundStyle(.muted)
      }

      statusView

      if showsCanonicalTranscriptAlongsideWork {
        Divider()
          .padding(.vertical, 8)
        canonicalTranscriptContent
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.bottom, bottomPadding)
    .keyboardSafe($showingDiscardProgressConfirmation) { transcript, isPresented in
      transcript.confirmationDialog(
        "Discard Transcription Progress?",
        isPresented: isPresented,
        titleVisibility: .visible
      ) {
        Button("Discard Progress", role: .destructive) {
          viewModel.discardTranscriptionProgress()
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(discardMessage)
      }
    }
  }

  private var discardMessage: String {
    if viewModel.transcriptProvenance == .podcastFeed {
      return
        """
        This permanently deletes all saved on-device replacement progress and stops the work if it \
        is running. The podcast feed transcript will remain available.
        """
    }
    return
      """
      This permanently deletes all saved progress and stops the transcription if it is running. \
      The next transcription will start from the beginning.
      """
  }

  @ViewBuilder
  private var statusView: some View {
    switch viewModel.transcriptionStatus {
    case .none:
      if viewModel.transcriptDisplay == .decodeFailed {
        transcriptDecodeFailureView
      } else {
        transcribeButton
      }
    case .queued(let position, let total):
      VStack(alignment: .leading, spacing: 8) {
        Text("Queued for transcription — position \(position) of \(total)")
          .foregroundStyle(.muted)
        pauseTranscriptionButton
        if viewModel.canDiscardTranscriptionProgress {
          discardTranscriptionProgressButton
        }
      }
    case .transcribing(let progress):
      VStack(alignment: .leading, spacing: 8) {
        if progress > 0 {
          ProgressView(value: progress) {
            Text("Transcribing…")
              .foregroundStyle(.muted)
          } currentValueLabel: {
            Text(progress, format: .percent.precision(.fractionLength(0)))
              .foregroundStyle(.muted)
          }
        } else {
          HStack(spacing: 8) {
            ProgressView()
            Text("Transcribing…")
              .foregroundStyle(.muted)
          }
        }
        pauseTranscriptionButton
        discardTranscriptionProgressButton
      }
    case .paused(let progress):
      VStack(alignment: .leading, spacing: 8) {
        ProgressView(value: progress) {
          Text("Transcription paused")
            .foregroundStyle(.muted)
        } currentValueLabel: {
          Text(progress, format: .percent.precision(.fractionLength(0)))
            .foregroundStyle(.muted)
        }
        if viewModel.isTranscriptionAvailable {
          resumeTranscriptionButton
        } else {
          transcriptionUnavailableView
        }
        discardTranscriptionProgressButton
      }
    case .pausing:
      HStack(spacing: 8) {
        ProgressView()
        Text("Pausing transcription…")
          .foregroundStyle(.muted)
      }
    case .discarding:
      HStack(spacing: 8) {
        ProgressView()
        Text("Discarding transcription progress…")
          .foregroundStyle(.muted)
      }
    case .transcribed:
      VStack(alignment: .leading, spacing: 8) {
        if viewModel.canReplacePublisherTranscript {
          replacePublisherTranscriptButton
        }
        transcriptContent
      }
    case .failed:
      VStack(alignment: .leading, spacing: 8) {
        Text("Transcription failed")
          .foregroundStyle(.danger)
        if viewModel.isTranscriptionAvailable {
          AppIcon.transcribeEpisode
            .labelButton("Retry") {
              viewModel.transcribe()
            }
            .buttonStyle(.bordered)
            .foregroundStyle(.accentText)
        } else {
          transcriptionUnavailableView
        }
        if viewModel.canDiscardTranscriptionProgress {
          discardTranscriptionProgressButton
        }
      }
    }
  }

  private var showsCanonicalTranscriptAlongsideWork: Bool {
    guard viewModel.transcriptProvenance == .podcastFeed else { return false }
    switch viewModel.transcriptDisplay {
    case .empty, .text:
      break
    case .notTranscribed, .loading, .decodeFailed:
      return false
    }
    switch viewModel.transcriptionStatus {
    case .queued, .transcribing, .paused, .pausing, .discarding, .failed:
      return true
    case .none, .transcribed:
      return false
    }
  }

  @ViewBuilder
  private var transcriptContent: some View {
    switch viewModel.transcriptDisplay {
    case .notTranscribed:
      transcribeButton
    case .loading:
      HStack(spacing: 8) {
        ProgressView()
        Text("Loading transcript…")
          .foregroundStyle(.muted)
      }
    case .decodeFailed:
      transcriptDecodeFailureView
    case .empty:
      Text("No speech detected")
        .foregroundStyle(.muted)
    case .text:
      canonicalTranscriptContent
    }
  }

  @ViewBuilder
  private var canonicalTranscriptContent: some View {
    switch viewModel.transcriptDisplay {
    case .empty:
      Text("No speech detected")
        .foregroundStyle(.muted)
    case .text(let segments):
      LazyVStack(alignment: .leading, spacing: paragraphSpacing) {
        ForEach(segments.indices, id: \.self) { index in
          Text(segments[index].text)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    case .notTranscribed, .loading, .decodeFailed:
      EmptyView()
    }
  }

  private var bottomPadding: CGFloat {
    switch viewModel.transcriptDisplay {
    case .notTranscribed, .loading, .decodeFailed, .empty: 8
    case .text: 0
    }
  }

  private var transcribeButton: some View {
    AppIcon.transcribeEpisode
      .labelButton {
        viewModel.transcribe()
      }
      .buttonStyle(.bordered)
      .foregroundStyle(.accentText)
  }

  private var replacePublisherTranscriptButton: some View {
    ViewThatFits(in: .horizontal) {
      AppIcon.transcribeEpisode
        .labelButton(
          "Replace with On-Device Transcription",
          action: viewModel.transcribe
        )
        .fixedSize(horizontal: true, vertical: false)
      AppIcon.transcribeEpisode
        .labelButton("Replace Transcript", action: viewModel.transcribe)
        .fixedSize(horizontal: true, vertical: false)
      AppIcon.transcribeEpisode
        .imageButton(action: viewModel.transcribe)
    }
    .buttonStyle(.bordered)
    .foregroundStyle(.accentText)
  }

  private var pauseTranscriptionButton: some View {
    AppIcon.pauseTranscription
      .labelButton {
        viewModel.pauseTranscription()
      }
      .buttonStyle(.bordered)
      .foregroundStyle(.accentText)
  }

  private var resumeTranscriptionButton: some View {
    AppIcon.resumeTranscription
      .labelButton {
        viewModel.transcribe()
      }
      .buttonStyle(.bordered)
      .foregroundStyle(.accentText)
  }

  private var discardTranscriptionProgressButton: some View {
    AppIcon.discardTranscriptionProgress
      .labelButton {
        showingDiscardProgressConfirmation = true
      }
      .buttonStyle(.bordered)
      .foregroundStyle(.danger)
  }

  private var transcriptionUnavailableView: some View {
    Text("On-device transcription isn't available right now.")
      .foregroundStyle(.muted)
  }

  private var transcriptDecodeFailureView: some View {
    TranscriptDecodeFailureView(
      canTranscribeAgain: viewModel.isTranscriptionAvailable,
      transcribe: viewModel.transcribe
    )
  }
}
