// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import SwiftUI

struct EpisodeSwipeViewModifier<ViewModel: ManagingEpisodes>: ViewModifier {
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.userSettings) private var userSettings

  let viewModel: ViewModel
  let episode: ViewModel.EpisodeType

  @State private var activeDialog: Dialog?

  private enum Dialog: Identifiable {
    case rate
    case tag

    var id: Self { self }
  }

  func body(content: Content) -> some View {
    content
      .swipeActions(edge: .leading) {
        leadingActions
      }
      .swipeActions(edge: .trailing) {
        ForEach(renderedActions, id: \.self) { action in
          trailingAction(action)
        }
      }
      .keyboardSafe($activeDialog) { row, activeDialog in
        row
          .confirmationDialog(
            "Rate Episode",
            isPresented: isPresented(.rate, in: activeDialog),
            titleVisibility: .visible
          ) {
            ratingDialogButtons
          }
          .confirmationDialog(
            "Tag",
            isPresented: isPresented(.tag, in: activeDialog),
            titleVisibility: .visible
          ) {
            tagDialogButtons
          }
      }
  }

  // MARK: - Leading (Queue) Actions

  @ViewBuilder private var leadingActions: some View {
    if episode.queued {
      AppIcon.removeFromQueue.swipeButton {
        viewModel.removeEpisodeFromQueue(episode)
      }

      if !(episode.queueOrder == 0) {
        AppIcon.moveToTop.swipeButton {
          viewModel.queueEpisodeOnTop(episode, swipeAction: true)
        }
      }

      if !viewModel.isEpisodeAtBottomOfQueue(episode) {
        AppIcon.moveToBottom.swipeButton {
          viewModel.queueEpisodeAtBottom(episode, swipeAction: true)
        }
      }
    } else {
      AppIcon.queueAtTop.swipeButton {
        viewModel.queueEpisodeOnTop(episode, swipeAction: true)
      }

      AppIcon.queueAtBottom.swipeButton {
        viewModel.queueEpisodeAtBottom(episode, swipeAction: true)
      }
    }
  }

  // MARK: - Trailing (Configurable) Actions

  @ViewBuilder private func trailingAction(_ action: UserSettings.EpisodeSwipeAction) -> some View {
    switch action {
    case .playPause:
      if viewModel.isEpisodePlaying(episode) {
        AppIcon.pauseButton.swipeButton {
          viewModel.pauseEpisode(episode)
        }
      } else {
        AppIcon.playNow.swipeButton {
          viewModel.playEpisode(episode)
        }
      }

    case .rate:
      AppIcon.rating(for: episode.rating)
        .swipeButton {
          activeDialog = .rate
        }

    case .markFinished:
      AppIcon.markEpisodeFinished.swipeButton {
        viewModel.markEpisodeFinished(episode)
      }

    case .cache:
      switch episode.cacheStatus {
      case .uncached:
        AppIcon.cacheEpisode.swipeButton {
          viewModel.cacheEpisode(episode)
        }
      case .caching:
        AppIcon.cancelEpisodeDownload.swipeButton {
          viewModel.uncacheEpisode(episode)
        }
      case .cached:
        AppIcon.uncacheEpisode.swipeButton {
          viewModel.uncacheEpisode(episode)
        }
      }

    case .saveInCache:
      if episode.saveInCache {
        AppIcon.unsaveEpisodeFromCache.swipeButton {
          viewModel.unsaveEpisodeFromCache(episode)
        }
      } else {
        AppIcon.saveEpisodeInCache.swipeButton {
          viewModel.saveEpisodeInCache(episode)
        }
      }

    case .tag:
      AppIcon.tag.swipeButton {
        activeDialog = .tag
      }

    case .transcribe:
      AppIcon.transcribeEpisode
        .swipeButton {
          viewModel.transcribeEpisode(episode)
        }
    }
  }

  // MARK: - Dialogs

  @ViewBuilder private var ratingDialogButtons: some View {
    Button(AppIcon.loveEpisode.text) {
      viewModel.rateEpisode(episode, rating: .loved)
    }
    Button(AppIcon.likeEpisode.text) {
      viewModel.rateEpisode(episode, rating: .liked)
    }
    Button(AppIcon.dislikeEpisode.text) {
      viewModel.rateEpisode(episode, rating: .disliked)
    }
    Button(AppIcon.notInterestedEpisode.text) {
      viewModel.rateEpisode(episode, rating: .notInterested)
    }
    if episode.rating != nil {
      Button(AppIcon.clearRating.text, role: .destructive) {
        viewModel.rateEpisode(episode, rating: nil)
      }
    }
  }

  @ViewBuilder private var tagDialogButtons: some View {
    ForEach(addableTags) { tag in
      Button("Add \(tag.name)") {
        viewModel.addTag(tag.id, to: episode)
      }
    }
    ForEach(removableTags) { tag in
      Button("Remove \(tag.name)", role: .destructive) {
        viewModel.removeTag(tag.id, from: episode)
      }
    }
  }

  // MARK: - Helpers

  // The configured actions that currently apply to this episode, in order.
  // Falls back to Play/Pause so the swipe-left row is never empty — e.g. when
  // the only configured action is Tag and no tags exist, or Mark Finished
  // on an already-finished episode.
  private var renderedActions: [UserSettings.EpisodeSwipeAction] {
    let available = userSettings.episodeSwipeActions.filter(isAvailable)
    return available.isEmpty ? [.playPause] : available
  }

  private func isAvailable(_ action: UserSettings.EpisodeSwipeAction) -> Bool {
    switch action {
    case .playPause, .rate, .saveInCache:
      true
    case .markFinished:
      !episode.finished
    case .transcribe:
      viewModel.canTranscribe(episode)
    case .cache:
      switch episode.cacheStatus {
      case .uncached: true
      case .caching, .cached: viewModel.canClearCache(episode)
      }
    case .tag:
      !addableTags.isEmpty || !removableTags.isEmpty
    }
  }

  private var addableTags: [Tag] {
    guard let assigned = viewModel.tagIDs(for: episode) else { return [] }
    return sharedState.tags.filter { !assigned.contains($0.id) }
  }

  private var removableTags: [Tag] {
    guard let assigned = viewModel.tagIDs(for: episode) else { return [] }
    return sharedState.tags.filter { assigned.contains($0.id) }
  }

  private func isPresented(_ dialog: Dialog, in activeDialog: Binding<Dialog?>) -> Binding<Bool> {
    Binding(
      get: { activeDialog.wrappedValue == dialog },
      set: { isPresented in
        if isPresented {
          activeDialog.wrappedValue = dialog
        } else if activeDialog.wrappedValue == dialog {
          activeDialog.wrappedValue = nil
        }
      }
    )
  }
}

extension View {
  func episodeSwipeActions<ViewModel: ManagingEpisodes>(
    viewModel: ViewModel,
    episode: ViewModel.EpisodeType
  ) -> some View {
    self.modifier(EpisodeSwipeViewModifier(viewModel: viewModel, episode: episode))
  }
}
