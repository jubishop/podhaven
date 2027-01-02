// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import PodHavenData
import PodHavenKitTesting
import Testing

@testable import PodHaven

// The cache manager stays stopped: its reads of the episodes a load queues
// would take the hold these tests place on the restore's episode read.
@Suite("of On Deck recovery restore tests", .container, .timeLimit(.minutes(5)))
@MainActor struct OnDeckRecoveryRestoreTests {
  @DynamicInjected(\.fakeEpisodeAssetLoader) private var episodeAssetLoader
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.stateManager) private var stateManager

  private let duration = CMTime.seconds(240)

  init() async throws {
    stateManager.start()
    PlayHelpers.setupCommandHandling()
  }

  enum FailedLoad: CaseIterable {
    case recoveryReload, selection
  }

  @Test(
    "a selection during a failed load's On Deck restore leaves the recovery episode queued",
    arguments: FailedLoad.allCases,
    [OnDeckRecoveryState.Cause.failedRestore, .mediaServicesReset]
  )
  func selectionDuringRestoreKeepsRecoveryEpisodeQueued(
    failedLoad: FailedLoad,
    cause: OnDeckRecoveryState.Cause
  ) async throws {
    let podcastEpisode = try await PlayHelpers.awaitOnDeckRecoveryReload(
      cause,
      duration: duration,
      currentTime: .seconds(100)
    )
    let fakeRepo = try #require(repo as? FakeRepo)
    let incoming =
      switch failedLoad {
      case .recoveryReload: podcastEpisode
      case .selection: try await Create.podcastEpisode()
      }
    let selected = try await Create.podcastEpisode()
    await episodeAssetLoader.respond(
      to: incoming.episode.mediaURL,
      error: TestError.assetLoadFailure(incoming)
    )
    await episodeAssetLoader.respond(to: selected.episode.mediaURL, data: (true, duration))
    PlayHelpers.failAudioSessionConfiguration()
    let load = Task {
      switch failedLoad {
      case .recoveryReload:
        let reload = await playManager.play()
        await reload?.value
      case .selection:
        _ = try await playManager.play(incoming)
      }
    }
    try await PlayHelpers.waitForFailedAudioSessionConfigurationAttempt()
    await playManager.seek(to: .seconds(130))

    fakeRepo.podcastEpisodeFetchHold.holdNext()
    try await PlayHelpers.recoverAudioSessionConfiguration()
    try await fakeRepo.podcastEpisodeFetchHold.awaitParked()
    #expect(sharedState.onDeck == nil)

    PlayHelpers.failAudioSessionConfiguration()
    let selection = Task { try await playManager.play(selected) }
    try await PlayHelpers.waitForFailedAudioSessionConfigurationAttempt()
    fakeRepo.podcastEpisodeFetchHold.release()
    switch failedLoad {
    case .recoveryReload: try await load.valueUnlessCancelled()
    case .selection:
      await #expect(throws: (any Error).self) { try await load.valueUnlessCancelled() }
    }

    try await PlayHelpers.recoverAudioSessionConfiguration()
    _ = try await selection.valueUnlessCancelled()
    try await PlayHelpers.waitForOnDeck(selected)
    let queuedIDs = try await QueueHelpers.queuedEpisodeIDs
    #expect(queuedIDs.contains(podcastEpisode.id))
  }
}
