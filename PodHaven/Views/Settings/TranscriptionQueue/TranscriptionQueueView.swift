// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import PodHavenData
import PodHavenKit
import SwiftUI

struct TranscriptionQueueView: View {
  @State private var viewModel: TranscriptionQueueViewModel

  init(viewModel: TranscriptionQueueViewModel = TranscriptionQueueViewModel()) {
    self._viewModel = State(initialValue: viewModel)
  }

  var body: some View {
    content
      .navigationTitle("Transcription Queue")
      .toolbar { toolbar }
      .environment(\.editMode, $viewModel.editMode.environmentValue)
      .toolbarRole(.editor)
      .motionAnimation(.default, value: viewModel.entries)
      .task(viewModel.execute)
  }

  @ViewBuilder
  private var content: some View {
    switch viewModel.loadingState {
    case .loading:
      VStack {
        ProgressView("Loading Transcription Queue…")
          .foregroundStyle(.muted)
          .padding()
        Spacer()
      }
    case .loaded:
      if viewModel.entries.isEmpty {
        ContentUnavailableView {
          AppIcon.transcribeEpisode.label("No Transcriptions")
        } description: {
          Text("Episodes you choose to transcribe will appear here.")
            .foregroundStyle(.muted)
        }
      } else {
        queueList
      }
    case .failed:
      ContentUnavailableView {
        AppIcon.error.label("Couldn't Load Queue")
      } description: {
        Text("PodHaven couldn't load the episodes waiting for transcription.")
          .foregroundStyle(.muted)
      } actions: {
        Button("Try Again") {
          viewModel.retry()
        }
        .foregroundStyle(.accentText)
      }
    }
  }

  private var queueList: some View {
    List {
      ForEach(viewModel.waitingEntries) { entry in
        queueRow(entry)
          .listRow()
          .swipeActions(edge: .leading, allowsFullSwipe: false) {
            queueActions(for: entry.id)
          }
          .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            transcribeNowAction(for: entry.id)
          }
      }
      .onMove(perform: viewModel.move)
    }
    .safeAreaInset(edge: .top, spacing: 12) {
      if let activeEntry = viewModel.activeEntry {
        NavigationLink(
          value: Navigation.Destination.episode(DisplayedEpisode(activeEntry.episode))
        ) {
          TranscriptionQueueRow(entry: activeEntry)
            .dynamicTypeSize(.small ... .xxxLarge)
            .padding()
            .glassEffect(in: RoundedRectangle(cornerRadius: 12))
            .listMargins()
        }
        .buttonStyle(.plain)
      }
    }
  }

  @ViewBuilder
  private func queueActions(for episodeID: Episode.ID) -> some View {
    removeAction(for: episodeID)

    if viewModel.canMoveToTop(episodeID) {
      AppIcon.moveToTop
        .labelButton {
          viewModel.moveToTop(episodeID)
        }
        .labelStyle(.iconOnly)
    }
    if viewModel.canMoveToBottom(episodeID) {
      AppIcon.moveToBottom
        .labelButton {
          viewModel.moveToBottom(episodeID)
        }
        .labelStyle(.iconOnly)
    }
  }

  @ViewBuilder
  private func transcribeNowAction(for episodeID: Episode.ID) -> some View {
    if viewModel.canTranscribeNow(episodeID) {
      AppIcon.transcribeNow
        .labelButton {
          viewModel.transcribeNow(episodeID)
        }
        .labelStyle(.iconOnly)
    }
  }

  private func removeAction(for episodeID: Episode.ID) -> some View {
    AppIcon.removeFromQueue
      .labelButton {
        viewModel.remove(episodeID)
      }
      .labelStyle(.iconOnly)
  }

  @ViewBuilder
  private func queueRow(_ entry: TranscriptionQueueViewModel.Entry) -> some View {
    let row = TranscriptionQueueRow(
      entry: entry,
      isSelecting: viewModel.editMode.isEditing,
      isSelected: Binding(
        get: { viewModel.selectedEpisodeIDs.contains(entry.id) },
        set: { viewModel.setSelected($0, episodeID: entry.id) }
      )
    )
    .listRowSeparator()

    if viewModel.editMode.isEditing {
      row
    } else {
      NavigationLink(value: Navigation.Destination.episode(DisplayedEpisode(entry.episode))) {
        row
      }
    }
  }

  @ToolbarContentBuilder
  private var toolbar: some ToolbarContent {
    if viewModel.loadingState == .loaded, !viewModel.waitingEntries.isEmpty {
      if viewModel.editMode.isEditing, !viewModel.selectedEpisodeIDs.isEmpty {
        ToolbarItem(placement: .primaryAction) {
          Menu {
            AppIcon.moveToTop
              .labelButton {
                viewModel.moveSelectedToTop()
              }
              .disabled(!viewModel.canMoveSelectedToTop)

            AppIcon.moveToBottom
              .labelButton {
                viewModel.moveSelectedToBottom()
              }
              .disabled(!viewModel.canMoveSelectedToBottom)

            Divider()

            AppIcon.removeFromQueue.labelButton {
              viewModel.removeSelected()
            }
          } label: {
            AppIcon.moreActions.image
          }
        }
      }

      ToolbarItem(placement: .primaryAction) {
        if viewModel.editMode.isEditing {
          Menu {
            AppIcon.editFinished.labelButton {
              viewModel.editMode = .inactive
            }
            if !viewModel.allSelected {
              AppIcon.selectAll.labelButton {
                viewModel.selectAll()
              }
            }
            if !viewModel.selectedEpisodeIDs.isEmpty {
              AppIcon.unselectAll.labelButton {
                viewModel.deselectAll()
              }
            }
          } label: {
            AppIcon.editFinished.image
          }
        } else {
          AppIcon.editItems.labelButton {
            viewModel.editMode = .active
          }
        }
      }
    }
  }
}

private struct TranscriptionQueueRow: View {
  let entry: TranscriptionQueueViewModel.Entry
  let isSelecting: Bool
  @Binding var isSelected: Bool

  @ScaledMetric(relativeTo: .body) private var imageSize: CGFloat = 56

  init(
    entry: TranscriptionQueueViewModel.Entry,
    isSelecting: Bool = false,
    isSelected: Binding<Bool> = .constant(false)
  ) {
    self.entry = entry
    self.isSelecting = isSelecting
    self._isSelected = isSelected
  }

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      SquareImage(image: entry.episode.image, size: imageSize)
        .selectable(isSelecting: isSelecting, isSelected: $isSelected)

      VStack(alignment: .leading, spacing: 5) {
        Text(entry.episode.title)
          .font(.body)
          .lineLimit(2, reservesSpace: true)
          .multilineTextAlignment(.leading)

        HStack(spacing: 8) {
          ProgressView(value: entry.progress, total: 1)
            .tint(entry.isActive ? Color.accentColor : Color.secondary)
            .frame(maxWidth: .infinity)

          Text(entry.progressText)
            .font(.caption)
            .foregroundStyle(entry.isActive ? .accentText : .muted)
            .monospacedDigit()
            .fixedSize(horizontal: true, vertical: false)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .contentShape(Rectangle())
  }
}
