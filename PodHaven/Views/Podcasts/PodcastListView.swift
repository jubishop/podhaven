// Copyright Justin Bishop, 2025

import Foundation
import PodHavenData
import PodHavenKit
import SwiftUI
import Tagged

struct PodcastListView<Podcast: PodcastListable>: View {
  @ScaledMetric(relativeTo: .body) private var imageSize: CGFloat = 76

  private let podcastWithMetadata: PodcastWithEpisodeMetadata<Podcast>
  private let isSelecting: Bool
  private let isSelected: Binding<Bool>

  init(
    podcastWithMetadata: PodcastWithEpisodeMetadata<Podcast>,
    isSelecting: Bool = false,
    isSelected: Binding<Bool> = .constant(false)
  ) {
    self.podcastWithMetadata = podcastWithMetadata
    self.isSelecting = isSelecting
    self.isSelected = isSelected
  }

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      podcastImage
      podcastInfoSection
    }
  }

  var podcastImage: some View {
    SquareImage(
      image: podcastWithMetadata.image,
      size: imageSize
    )
    .selectable(
      isSelecting: isSelecting,
      isSelected: isSelected
    )
  }

  var podcastInfoSection: some View {
    VStack(alignment: .leading) {
      Text(podcastWithMetadata.title)
        .font(.body)
        .lineLimit(2, reservesSpace: true)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .topLeading)

      Spacer(minLength: 4)

      // Metadata Row
      HStack(spacing: 0) {
        if let mostRecentEpisodeDate = podcastWithMetadata.mostRecentEpisodeDate {
          if let cadence = podcastWithMetadata.resolvedFreshnessCadence {
            FreshnessMetadataItem(
              cadence: cadence,
              value: mostRecentEpisodeDate.usShort,
              style: .compact
            )
          } else {
            CompactMetadataItem(appIcon: .publishDate, value: mostRecentEpisodeDate.usShort)
          }
        }

        Spacer(minLength: 4)

        CompactMetadataItem(appIcon: .episodeCount, value: "\(podcastWithMetadata.episodeCount) Ep")
      }
      .font(.footnote)
    }
    .frame(minHeight: imageSize)
  }
}
