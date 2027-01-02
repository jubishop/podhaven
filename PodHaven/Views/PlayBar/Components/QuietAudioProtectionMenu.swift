// Copyright Justin Bishop, 2026

import PodHavenData
import PodHavenKit
import SwiftUI

enum QuietAudioProtectionHelp {
  static let text = """
    Controls how quiet a pause must be before it can be skipped. High (−60 dBFS) protects fainter \
    sounds. Medium (−55 dBFS) and Low (−50 dBFS) allow more background noise, but may skip quiet speech.
    """
}

struct QuietAudioProtectionMenu: View {
  let mode: QuietAudioProtection
  let select: (QuietAudioProtection) -> Void

  var body: some View {
    Menu {
      ForEach(QuietAudioProtection.allCases) { choice in
        Button {
          select(choice)
        } label: {
          if choice == mode {
            AppIcon.selectionFilled.label(choice.title)
          } else {
            Text(choice.title)
          }
        }
      }
    } label: {
      AppIcon.quietAudioProtection.image
    }
  }
}
