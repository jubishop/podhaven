// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import PodHavenData
import PodHavenKit
import SwiftUI
import Tagged

struct EpisodeListView<Episode: EpisodeListable>: View {
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.userSettings) private var userSettings

  @ScaledMetric(relativeTo: .body) private var imageSize: CGFloat = 64
  @ScaledMetric(relativeTo: .caption) private var statusIconSize: CGFloat = 12

  private let episode: Episode
  private let alwaysShowPodcastImage: Bool
  private let isSelecting: Bool
  private let isSelected: Binding<Bool>

  init(
    episode: Episode,
    alwaysShowPodcastImage: Bool = false,
    isSelecting: Bool = false,
    isSelected: Binding<Bool> = .constant(false)
  ) {
    self.episode = episode
    self.alwaysShowPodcastImage = alwaysShowPodcastImage
    self.isSelecting = isSelecting
    self.isSelected = isSelected
  }

  var body: some View {
    HStack(spacing: 4) {
      episodeImage
      StatusIconColumn(episode: episode, iconSpacing: 10, iconSize: statusIconSize)
      episodeInfoSection
    }
  }

  var episodeImage: some View {
    SquareImage(
      image: alwaysShowPodcastImage ? episode.podcastImage : episode.image,
      size: imageSize
    )
    .selectable(
      isSelecting: isSelecting,
      isSelected: isSelected
    )
  }

  var episodeInfoSection: some View {
    VStack(alignment: .leading) {
      Text(episode.title)
        .font(.body)
        .lineLimit(2, reservesSpace: true)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .topLeading)

      Spacer(minLength: 4)

      // Metadata Row
      HStack(spacing: 0) {
        CompactMetadataItem(appIcon: .publishDate, value: episode.pubDate.usShort)
        Spacer(minLength: 4)
        if let middleIcon {
          middleIcon.label
            .labelStyle(.iconOnly)
          Spacer(minLength: 4)
        }
        CompactMetadataItem(appIcon: .duration, value: durationText)
      }
      .font(.footnote)
    }
    .frame(minHeight: imageSize)
    .fixedSize(horizontal: false, vertical: true)
  }

  // MARK: - Private Helpers

  private var durationText: String {
    userSettings.showTimeRemainingInEpisodeLists
      ? (episode.duration.safe - sharedState.playbackPosition(of: episode).safe).shortDescription
      : episode.duration.safe.shortDescription
  }

  private var middleIcon: AppIcon? {
    if let rating = episode.rating {
      return .rating(for: rating)
    }
    if episode.isSaved, !episode.hasEmbedding {
      return .embeddingPending
    }
    return nil
  }
}
