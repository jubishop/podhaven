// Copyright Justin Bishop, 2026

import AppIntents
import Testing

@testable import PodHaven

@Suite("of widget intent tests")
struct WidgetIntentTests {
  @Test("PlayPauseIntent conforms to AudioPlaybackIntent and SetValueIntent")
  func playPauseIntentConformance() {
    let intent: any AudioPlaybackIntent = PlayPauseIntent()
    #expect(intent is PlayPauseIntent)
    #expect(intent is any SetValueIntent)
  }

  @Test("SkipForwardIntent conforms to AudioPlaybackIntent")
  func skipForwardIntentConformance() {
    let intent: any AudioPlaybackIntent = SkipForwardIntent()
    #expect(intent is SkipForwardIntent)
  }

  @Test("SkipBackwardIntent conforms to AudioPlaybackIntent")
  func skipBackwardIntentConformance() {
    let intent: any AudioPlaybackIntent = SkipBackwardIntent()
    #expect(intent is SkipBackwardIntent)
  }
}
