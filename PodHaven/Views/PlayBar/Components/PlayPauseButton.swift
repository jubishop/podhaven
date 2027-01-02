// Copyright Justin Bishop, 2025

import FactoryKit
import PodHavenData
import PodHavenKit
import SwiftUI

struct PlayPauseButton: View {
  @Injected(\.sharedState) private var sharedState

  let action: @MainActor () -> Void

  var body: some View {
    if sharedState.playbackStatus.waiting {
      Label {
        Text(AppIcon.loading.textKey)
      } icon: {
        AppIcon.loading.image
      }
      .labelStyle(.iconOnly)
      .disabled(true)
    } else if sharedState.playbackStatus.playing {
      AppIcon.pauseButton.imageButton(action: action)
    } else {
      AppIcon.playButton.imageButton(action: action)
    }
  }
}
