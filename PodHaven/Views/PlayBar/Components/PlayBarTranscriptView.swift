// Copyright Justin Bishop, 2026

import PodHavenData
import PodHavenKit
import SwiftUI

struct PlayBarTranscriptView: View {
  let transcript: Transcript
  let currentTime: TimeInterval

  @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
  @Environment(\.colorScheme) private var colorScheme

  private var activeSegmentIndex: Int? {
    transcript.activeSegmentIndex(at: currentTime)
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 18) {
          ForEach(transcript.segments.indices, id: \.self) { index in
            PlayBarTranscriptSegmentView(
              segment: transcript.segments[index],
              isActive: index == activeSegmentIndex
            )
            .id(index)
          }
        }
        .padding(16)
      }
      .scrollIndicators(.hidden)
      .onChange(of: activeSegmentIndex, initial: true) { _, activeSegmentIndex in
        guard let activeSegmentIndex else { return }
        withAnimation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.35)) {
          proxy.scrollTo(activeSegmentIndex, anchor: .center)
        }
      }
    }
    // The material alone leaves dark mode's pale text faint over light artwork, and light mode's dark
    // text faint over dark artwork.
    .background(
      colorScheme == .dark ? Color.black.opacity(0.55) : Color.white.opacity(0.4),
      in: .rect(cornerRadius: 16)
    )
    .background(.ultraThinMaterial, in: .rect(cornerRadius: 16))
  }
}

private struct PlayBarTranscriptSegmentView: View {
  let segment: TranscriptSegment
  let isActive: Bool

  private var attributedText: AttributedString {
    var text = AttributedString(segment.text)
    text.foregroundColor = isActive ? .primary : .muted
    if isActive {
      text.backgroundColor = .accentColor.opacity(0.45)
    }
    return text
  }

  var body: some View {
    Text(attributedText)
      .font(.body)
      .lineSpacing(5)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentTransition(.identity)
  }
}
