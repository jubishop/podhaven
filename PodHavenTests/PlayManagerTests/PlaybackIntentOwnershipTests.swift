// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Semaphore
import Tagged
import Testing

@testable import PodHaven

@Suite("of playback intent ownership", .container, .timeLimit(.minutes(5)))
@MainActor struct PlaybackIntentOwnershipTests {
  enum Restoration: CaseIterable { case startup, foreground, widget }
  enum Supersession: CaseIterable {
    case play, stop, missingThenPlay, missingThenStop
    var missing: Bool { self == .missingThenPlay || self == .missingThenStop }
    var stops: Bool { self == .stop || self == .missingThenStop }
  }

  private var playManager: PlayManager { Container.shared.playManager() }
  private var sharedState: SharedState { Container.shared.sharedState() }
  private var repo: FakeRepo { Container.shared.fakeRepo() }
  private var queue: FakeQueue { Container.shared.fakeQueue() }
  private var avPlayer: FakeAVPlayer { Container.shared.fakeAVPlayer() }
  private var assetLoader: FakeEpisodeAssetLoader { Container.shared.fakeEpisodeAssetLoader() }

  @Test(
    "persisted lookup cannot overwrite newer intent",
    arguments: Restoration.allCases,
    Supersession.allCases
  )
  func persistedLookupPreservesNewerIntent(
    restoration: Restoration,
    supersession: Supersession
  ) async throws {
    let (persisted, replacement) = try await Create.twoPodcastEpisodes()
    let storedID = supersession.missing ? Episode.ID(rawValue: -1) : persisted.id
    storedID.store(to: Container.shared.standardDefaults(), forKey: "currentEpisodeID")
    PlayHelpers.setupCommandHandling()
    repo.podcastEpisodeFetchHold.holdNext()
    let restoring = Task {
      await LogCapture.withSink { sink in
        switch restoration {
        case .startup: await playManager.start()
        case .foreground: await playManager.restorePersistedEpisodeForForeground()
        case .widget: await playManager.play(origin: .widget)?.value
        }
        return sink.captured()
      }
    }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    if supersession.stops {
      await playManager.stop()
    } else {
      try await playManager.play(replacement)
    }
    let newerRevision = playManager.playbackRequestRevision
    let playCount = avPlayer.playCallCount
    repo.podcastEpisodeFetchHold.release()
    let staleLogs = try await restoring.valueUnlessCancelled()

    #expect(playManager.playbackRequestRevision == newerRevision)
    #expect(avPlayer.playCallCount == playCount)
    if supersession.stops {
      #expect(sharedState.currentEpisodeID == nil)
      #expect(sharedState.onDeck == nil)
      #expect(avPlayer.current == nil)
      #expect(sharedState.playbackStatus == .stopped)
    } else {
      #expect(sharedState.currentEpisodeID == replacement.id)
      #expect(sharedState.onDeck?.id == replacement.id)
      #expect(
        (avPlayer.current?.asset as? AVURLAsset)?.url == replacement.episode.mediaURL.rawValue
      )
      #expect(avPlayer.timeControlStatus == .playing)
    }
    #expect(!staleLogs.contains { $0.message.contains("event=playRequest") })
  }

  @Test("obsolete widget restoration cannot consume a newer pending play")
  func obsoleteRestorationPreservesPendingPlay() async throws {
    let (persisted, replacement) = try await Create.twoPodcastEpisodes()
    persisted.id.store(to: Container.shared.standardDefaults(), forKey: "currentEpisodeID")
    PlayHelpers.setupCommandHandling()
    repo.podcastEpisodeFetchHold.holdNext()
    let restoring = Task {
      await LogCapture.withSink { sink in
        await playManager.play(origin: .widget)?.value
        return sink.captured()
      }
    }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    let entered = AsyncSemaphore(value: 0)
    let release = AsyncSemaphore(value: 0)
    await assetLoader.respond(to: replacement.episode.mediaURL) { _ in
      entered.signal()
      await release.wait()
      return (true, .seconds(60))
    }
    let playing = Task { try await playManager.play(replacement) }
    defer { release.signal() }
    try await entered.waitUnlessCancelled()
    repo.podcastEpisodeFetchHold.release()
    let staleLogs = try await restoring.valueUnlessCancelled()
    release.signal()
    _ = try await playing.valueUnlessCancelled()

    #expect(sharedState.onDeck?.id == replacement.id)
    #expect(avPlayer.timeControlStatus == .playing)
    #expect(avPlayer.playCallCount == 1)
    #expect(!staleLogs.contains { $0.message.contains("event=playRequest") })
  }

  @Test(
    "stop revokes an accepted load even when asset work ignores cancellation",
    arguments: [false, true]
  )
  func stopRevokesAcceptedLoad(cancelled: Bool) async throws {
    PlayHelpers.setupCommandHandling()
    let episode = try await Create.podcastEpisode()
    let entered = AsyncSemaphore(value: 0)
    let release = AsyncSemaphore(value: 0)
    await assetLoader.respond(to: episode.episode.mediaURL) { _ in
      entered.signal()
      await release.wait()
      return (true, .seconds(60))
    }
    let loading = Task { try await playManager.load(episode) }
    defer { release.signal() }
    try await entered.waitUnlessCancelled()
    let beforeStop = playManager.playbackRequestRevision
    let startStop = AsyncSemaphore(value: 0)
    let stopping = Task {
      await startStop.wait()
      await playManager.stop()
    }
    if cancelled { stopping.cancel() }
    startStop.signal()
    try await Wait.until(
      { @MainActor in playManager.playbackRequestRevision != beforeStop },
      { "Expected stop to accept a new playback request" }
    )
    release.signal()
    await stopping.value
    await #expect(throws: CancellationError.self) { try await loading.value }

    #expect(sharedState.onDeck == nil)
    #expect(sharedState.currentEpisodeID == nil)
    #expect(avPlayer.current == nil)
    #expect(sharedState.playbackStatus == .stopped)
  }

  @Test("a newer play survives stop waiting for its predecessor")
  func newerPlaySurvivesStopCleanup() async throws {
    PlayHelpers.setupCommandHandling()
    let (predecessor, replacement) = try await Create.twoPodcastEpisodes()
    let entered = AsyncSemaphore(value: 0)
    let release = AsyncSemaphore(value: 0)
    await assetLoader.respond(to: predecessor.episode.mediaURL) { _ in
      entered.signal()
      await release.wait()
      return (true, .seconds(60))
    }
    let loading = Task { try await playManager.load(predecessor) }
    defer { release.signal() }
    try await entered.waitUnlessCancelled()
    let beforeStop = playManager.playbackRequestRevision
    let stopping = Task { await playManager.stop() }
    try await Wait.until(
      { @MainActor in playManager.playbackRequestRevision != beforeStop },
      { "Expected stop to accept a new playback request" }
    )
    try await playManager.play(replacement)
    release.signal()
    try await stopping.valueUnlessCancelled()
    await #expect(throws: CancellationError.self) { try await loading.value }

    #expect(sharedState.onDeck?.id == replacement.id)
    #expect(sharedState.currentEpisodeID == replacement.id)
    #expect((avPlayer.current?.asset as? AVURLAsset)?.url == replacement.episode.mediaURL.rawValue)
    #expect(avPlayer.timeControlStatus == .playing)
  }

  @Test(
    "superseded media-services lookup preserves newer intent",
    arguments: Supersession.allCases
  )
  func supersededMediaServicesLookup(supersession: Supersession) async throws {
    let stops = supersession.stops
    let (interrupted, replacement) = try await Create.twoPodcastEpisodes()
    try await prepareMediaServicesRecovery(interrupted)
    if supersession.missing {
      _ = try await Container.shared.appDB().writer
        .write { db in
          try Episode.withIDs([interrupted.id]).deleteAll(db)
        }
    }
    repo.podcastEpisodeFetchHold.holdNext()
    let recovering = Task {
      await LogCapture.withSink { sink in
        await playManager.play(origin: .widget)?.value
        return sink.captured()
      }
    }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    if stops {
      await playManager.stop()
    } else {
      try await playManager.play(replacement)
    }
    let newerRevision = playManager.playbackRequestRevision
    let playCount = avPlayer.playCallCount
    repo.podcastEpisodeFetchHold.release()
    let staleLogs = try await recovering.valueUnlessCancelled()

    #expect(playManager.playbackRequestRevision == newerRevision)
    #expect(avPlayer.playCallCount == playCount)
    #expect(sharedState.onDeck?.id == (stops ? nil : replacement.id))
    #expect(sharedState.currentEpisodeID == (stops ? nil : replacement.id))
    #expect(!staleLogs.contains { $0.message.contains("event=playRequest") })
    if stops { #expect(avPlayer.current == nil) }
  }

  @Test("normal widget media-services recovery retains its request ownership")
  func normalMediaServicesRecoveryRetainsOwnership() async throws {
    let episode = try await Create.podcastEpisode()
    try await prepareMediaServicesRecovery(episode)
    repo.podcastEpisodeFetchHold.holdNext()
    let recovering = Task {
      await LogCapture.withSink { sink in
        await playManager.play(origin: .widget)?.value
        return sink.captured()
      }
    }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    let recoveryRevision = playManager.playbackRequestRevision
    repo.podcastEpisodeFetchHold.release()
    let staleLogs = try await recovering.valueUnlessCancelled()

    #expect(playManager.playbackRequestRevision == recoveryRevision)
    #expect(sharedState.onDeck?.id == episode.id)
    #expect(avPlayer.timeControlStatus == .playing)
    #expect(
      staleLogs.contains {
        $0.message.contains("event=playRequest requestID=\(recoveryRevision) origin=widget")
      }
    )
  }

  @Test("superseded recovery failure cannot clear a newer pending play")
  func supersededRecoveryFailurePreservesPendingPlay() async throws {
    let (interrupted, replacement) = try await Create.twoPodcastEpisodes()
    try await prepareMediaServicesRecovery(interrupted)
    let recoveryEntered = AsyncSemaphore(value: 0)
    let releaseRecovery = AsyncSemaphore(value: 0)
    await assetLoader.respond(to: interrupted.episode.mediaURL) { _ in
      recoveryEntered.signal()
      await releaseRecovery.wait()
      throw TestError.simulatedFailure
    }
    let recovering = Task { await playManager.play(origin: .widget)?.value }
    defer { releaseRecovery.signal() }
    try await recoveryEntered.waitUnlessCancelled()

    let replacementEntered = AsyncSemaphore(value: 0)
    let releaseReplacement = AsyncSemaphore(value: 0)
    await assetLoader.respond(to: replacement.episode.mediaURL) { _ in
      replacementEntered.signal()
      await releaseReplacement.wait()
      return (true, .seconds(60))
    }
    let replacing = Task { try await playManager.play(replacement) }
    defer { releaseReplacement.signal() }
    try await replacementEntered.waitUnlessCancelled()
    Container.shared.alert().config = nil
    releaseRecovery.signal()
    try await recovering.valueUnlessCancelled()
    #expect(Container.shared.alert().config == nil)
    releaseReplacement.signal()
    _ = try await replacing.valueUnlessCancelled()

    #expect(sharedState.onDeck?.id == replacement.id)
    #expect(avPlayer.timeControlStatus == .playing)
    #expect(avPlayer.playCallCount == 1)
  }

  @Test("stale foreground lookup preserves a newer widget request for the same episode")
  func staleForegroundLookupPreservesSameEpisodeRequest() async throws {
    PlayHelpers.setupCommandHandling()
    let episode = try await Create.podcastEpisode()
    try await PlayHelpers.failingAudioSessionConfiguration {
      try await playManager.play(episode)
    }
    repo.podcastEpisodeFetchHold.holdNext()
    let restoring = Task {
      await LogCapture.withSink { sink in
        await playManager.restorePersistedEpisodeForForeground()
        return sink.captured()
      }
    }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    try await playManager.play(episode, origin: .widget)
    repo.podcastEpisodeFetchHold.release()
    let staleLogs = try await restoring.valueUnlessCancelled()

    #expect(sharedState.onDeck?.id == episode.id)
    #expect(avPlayer.timeControlStatus == .playing)
    #expect(avPlayer.playCallCount == 1)
    #expect(!staleLogs.contains { $0.message.contains("event=widgetRouteRecoveryCancelled") })
  }

  // MARK: - Finishing During Recovery

  enum Recovery: CaseIterable {
    case failedRestoreReload, mediaServicesResetReload, itemFailure
  }

  private func suspendRecoveryLookup(
    _ recovery: Recovery
  ) async throws -> (episode: PodcastEpisode, recovering: Task<Void, Never>) {
    PlayHelpers.setupCommandHandling()
    let duration = CMTime.seconds(240)
    let currentTime = CMTime.seconds(100)
    let podcastEpisode: PodcastEpisode
    switch recovery {
    case .failedRestoreReload:
      podcastEpisode = try await PlayHelpers.awaitOnDeckRecoveryReload(
        .failedRestore,
        duration: duration,
        currentTime: currentTime
      )
    case .mediaServicesResetReload:
      podcastEpisode = try await PlayHelpers.awaitOnDeckRecoveryReload(
        .mediaServicesReset,
        duration: duration,
        currentTime: currentTime
      )
    case .itemFailure:
      podcastEpisode = try await Create.podcastEpisode()
      try await playManager.play(podcastEpisode)
    }

    repo.podcastEpisodeFetchHold.holdNext()
    let recovering = Task {
      guard recovery != .itemFailure else { return await playManager.handlePlaybackFailure() }
      await playManager.play()?.value
    }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    return (podcastEpisode, recovering)
  }

  @Test(
    "finishing an episode while its recovery looks it up plays the next episode",
    arguments: Recovery.allCases
  )
  func finishDuringRecoveryLookupAdvances(recovery: Recovery) async throws {
    let (finishedEpisode, recovering) = try await suspendRecoveryLookup(recovery)
    let nextEpisode = try await Create.podcastEpisode()
    try await queue.unshift(nextEpisode.id)

    let resolving = AsyncLatch<Void>()
    let resolved = AsyncLatch<Void>()
    queue.beforeNextEpisode {
      resolving.open()
      try await resolved.wait()
    }
    let finishing = Task { await playManager.finishEpisode() }
    try await resolving.wait()
    repo.podcastEpisodeFetchHold.release()
    try await recovering.valueUnlessCancelled()
    resolved.open()
    try await finishing.valueUnlessCancelled()

    try #require(sharedState.onDeck?.id == nextEpisode.id)
    try await PlayHelpers.awaitStatus(.playing)
    #expect(await playManager.settledOnDeckID == nextEpisode.id)
    #expect(try await QueueHelpers.queuedEpisodeIDs.isEmpty)
    #expect(try await repo.podcastEpisode(finishedEpisode.id)?.episode.finishDate != nil)
    #expect(Container.shared.alert().config?.title != "Error")
  }

  @Test(
    "finishing the last episode while its recovery looks it up doesn't bring it back",
    arguments: Recovery.allCases
  )
  func finishLastEpisodeDuringRecoveryLookupStops(recovery: Recovery) async throws {
    let (finishedEpisode, recovering) = try await suspendRecoveryLookup(recovery)

    await playManager.finishEpisode()
    repo.podcastEpisodeFetchHold.release()
    try await recovering.valueUnlessCancelled()

    #expect(sharedState.onDeck == nil)
    #expect(sharedState.currentEpisodeID == nil)
    #expect(sharedState.playbackStatus == .stopped)
    #expect(try await QueueHelpers.queuedEpisodeIDs.isEmpty)
    #expect(try await repo.podcastEpisode(finishedEpisode.id)?.episode.finishDate != nil)
  }

  @Test("an episode that ends with nothing to follow leaves a Siri request resolving")
  func endWithNothingToFollowKeepsResolvingRequest() async throws {
    let (endingEpisode, requestedEpisode) = try await Create.twoPodcastEpisodes()
    await Container.shared.appLauncher().prepareForPlayback()
    try await playManager.play(endingEpisode)

    repo.podcastEpisodeFetchHold.holdNext(for: requestedEpisode.id)
    async let request = Container.shared.siriPlayback().play(.episode(requestedEpisode.id))
    try await repo.podcastEpisodeFetchHold.awaitParked()
    avPlayer.finishEpisode()
    try await PlayHelpers.awaitStatus(.stopped)
    #expect(sharedState.onDeck == nil)
    repo.podcastEpisodeFetchHold.release()

    #expect(await request == .played)
    #expect(sharedState.onDeck?.id == requestedEpisode.id)
  }

  private func prepareMediaServicesRecovery(_ episode: PodcastEpisode) async throws {
    PlayHelpers.setupCommandHandling()
    try await playManager.load(episode)
    let oldPlayer = avPlayer
    Container.shared.notifier()
      .continuation(for: AVAudioSession.mediaServicesWereResetNotification)
      .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))
    try await Wait.until(
      { @MainActor in
        avPlayer != oldPlayer
          && Container.shared.alert().config?.title == "Audio Services Restarted"
      },
      { "Expected media-services reset to finish" }
    )
  }
}
