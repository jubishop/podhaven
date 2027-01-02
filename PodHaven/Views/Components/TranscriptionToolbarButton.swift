// Copyright Justin Bishop, 2026

import PodHavenData
import PodHavenKit
import SwiftUI

struct TranscriptionToolbarButton: View {
  let status: TranscriptionStatus
  let transcribe: () -> Void
  let pause: () -> Void

  var body: some View {
    Button {
      if status.canPause {
        pause()
      } else {
        transcribe()
      }
    } label: {
      switch status {
      case .queued, .transcribing, .pausing:
        AppIcon.pauseTranscription.image
          .symbolEffect(.pulse, isActive: isTranscribing)
      case .discarding:
        AppIcon.discardTranscriptionProgress.image
      case .paused:
        AppIcon.resumeTranscription.image
      case .none, .transcribed, .failed:
        AppIcon.transcribeEpisode.image
      }
    }
    .disabled(!status.canTranscribe && !status.canPause)
  }

  private var isTranscribing: Bool {
    guard case .transcribing = status else { return false }
    return true
  }
}
