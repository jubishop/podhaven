// Copyright Justin Bishop, 2027

import CoreMedia
import FactoryKit
import Foundation
import MediaPlayer
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Semaphore
import Testing

#if canImport(UIKit)
import UIKit
#endif

extension PlayHelpers {
  private static var sharedState: SharedState { Container.shared.sharedState() }

  // MARK: - Recovery Helpers

  static func waitForMediaServicesResetAlert() async throws {
    try await Wait.until(
      { @MainActor in
        Container.shared.fakeAlert().latest?.title == "Audio Services Restarted"
      },
      { "Expected an audio-services reset explanation" }
    )
  }

  // Leaves the episode On Deck at currentTime, awaiting the reload Play starts.
  static func awaitOnDeckRecoveryReload(
    _ cause: OnDeckRecoveryState.Cause,
    duration: CMTime,
    currentTime: CMTime
  ) async throws -> PodcastEpisode {
    let episodeAssetLoader = Container.shared.fakeEpisodeAssetLoader()
    let playManager = Container.shared.playManager()
    let podcastEpisode = try await Create.podcastEpisode(
      Create.unsavedEpisode(duration: duration, currentTime: currentTime)
    )
    let mediaURL = podcastEpisode.episode.mediaURL

    switch cause {
    case .failedRestore:
      sharedState.currentEpisodeID = podcastEpisode.id
      await episodeAssetLoader.respond(
        to: mediaURL,
        error: TestError.assetLoadFailure(podcastEpisode)
      )
      await playManager.start()
    case .mediaServicesReset:
      await playManager.start()
      await episodeAssetLoader.respond(to: mediaURL, data: (true, duration))
      try await load(podcastEpisode)
      try await waitFor(currentTime)
      let loadedPlayer = Container.shared.fakeAVPlayer()

      Container.shared.notifier()
        .continuation(for: AudioSession.mediaServicesWereResetNotification)
        .yield(Notification(name: AudioSession.mediaServicesWereResetNotification))

      try await Wait.until(
        { @MainActor in Container.shared.fakeAVPlayer() != loadedPlayer },
        { "Expected a new AVPlayer after the media services reset" }
      )
      try await waitForMediaServicesResetAlert()
    }

    try await waitForOnDeck(podcastEpisode)
    try await waitFor(.paused)
    try await waitFor(currentTime)
    #expect(Container.shared.fakeAVPlayer().seekRequests.isEmpty)
    await episodeAssetLoader.respond(to: mediaURL, data: (true, duration))
    return podcastEpisode
  }

  // MARK: - Artwork Helpers

  #if canImport(UIKit)
  static func solidColorImage(_ color: UIColor) -> UIImage {
    let size = CGSize(width: 100, height: 100)
    return UIGraphicsImageRenderer(size: size)
      .image { context in
        color.setFill()
        context.fill(CGRect(origin: .zero, size: size))
      }
  }

  static func waitForOnDeckArtwork() async throws {
    try await Wait.until(
      { @MainActor in
        let hasArtwork = await nowPlayingHasArtwork
        return sharedState.onDeck?.artwork != nil && hasArtwork
      },
      { @MainActor in
        """
        sharedState.onDeck?.artwork: \(sharedState.onDeck?.artwork != nil), \
        nowPlayingHasArtwork: \(await nowPlayingHasArtwork)
        """
      }
    )
  }

  static func executeMidImageFetch(
    for imageURL: URL,
    image: UIImage = solidColorImage(.white),
    _ block: @escaping @Sendable () async throws -> Void
  ) {
    let fetchBegun = AsyncSemaphore(value: 0)
    let finishFetching = AsyncSemaphore(value: 0)
    Container.shared.fakeArtworkLoader()
      .respond(to: imageURL) {
        fetchBegun.signal()
        await finishFetching.wait()
        return image
      }
    Task {
      do {
        try await fetchBegun.waitUnlessCancelled()
        try await block()
      } catch {
        Issue.record(error)
      }
      finishFetching.signal()
    }
  }

  @PlayActor
  private static var nowPlayingHasArtwork: Bool {
    withNowPlayingInfo { $0?[MPMediaItemPropertyArtwork] != nil }
  }
  #endif
}
