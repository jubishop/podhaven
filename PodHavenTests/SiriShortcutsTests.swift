// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import MediaIntents
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

@Suite("of Siri's fixed phrases", .container, .timeLimit(.minutes(5)))
@MainActor struct SiriShortcutsTests {
  @DynamicInjected(\.fakeAudioSession) private var audioSession
  @DynamicInjected(\.fakeEpisodeAssetLoader) private var episodeAssetLoader
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.fakeQueue) private var fakeQueue
  @DynamicInjected(\.fakeRepo) private var fakeRepo
  private var sleeper: FakeSleeper { Container.shared.fakeSleeper() }

  private func next() async throws { _ = try await PlayNextEpisodeIntent().perform() }
  private func resume() async throws { _ = try await ResumeEpisodeIntent().perform() }

  private func start(_ episode: PodcastEpisode) async throws {
    await Container.shared.appLauncher().prepareForPlayback()
    try await playManager.play(episode)
    try await PlayHelpers.awaitStatus(.playing)
  }

  // As while another app's audio plays, which keeps a launch from loading the current episode.
  private func refuseActivation() {
    audioSession.activationError {
      $0 = NSError(
        domain: NSOSStatusErrorDomain,
        code: AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue
      )
    }
  }

  // A launch that couldn't load the current episode, which plays again only once it reloads.
  // Starts only the player, since the cache manager also fetches the current episode.
  private func failLaunchRestore(of episode: PodcastEpisode) async {
    sharedState.currentEpisodeID = episode.id
    await episodeAssetLoader.respond(
      to: episode.episode.mediaURL,
      error: TestError.assetLoadFailure(episode)
    )
    await playManager.start()
    #expect(await playManager.onDeckRecoveryEpisodeID == episode.id)
  }

  private func isFinished(_ episode: PodcastEpisode) async throws -> Bool {
    try #require(try await repo.podcastEpisode(episode.id)).episode.finishDate != nil
  }

  private func queuePosition(_ episode: PodcastEpisode) async throws -> Int? {
    try #require(try await repo.podcastEpisode(episode.id)).episode.queueOrder
  }

  // MARK: - Next

  @Test("next finishes the current episode and plays the top of Up Next")
  func nextWithCurrent() async throws {
    let (current, top, later) = try await Create.threePodcastEpisodes()
    try await queue.append([top.id, later.id])
    try await start(current)
    try await next()

    #expect(try await isFinished(current))
    #expect(try await queuePosition(current) == nil)
    #expect(try await queuePosition(top) == nil)
    #expect(try await queuePosition(later) == 0)
    #expect(try await !isFinished(top))
    #expect(sharedState.currentEpisodeID == top.id)
    #expect(sharedState.playbackStatus.playing)
    #expect(await playManager.settledOnDeckID == top.id)
  }

  @Test("next finishes the episode that a new launch restores", arguments: [true, false])
  func nextAfterLaunch(launchLoads: Bool) async throws {
    let (current, top) = try await Create.twoPodcastEpisodes()
    try await queue.append(top.id)
    sharedState.currentEpisodeID = current.id
    if !launchLoads {
      refuseActivation()
      await #expect(throws: PlayAudioFailure.unavailable) { try await next() }
      #expect(try await !isFinished(current))
      #expect(sharedState.currentEpisodeID == current.id)
      audioSession.activationError { $0 = nil }
    }
    try await next()

    #expect(try await isFinished(current))
    #expect(try await queuePosition(current) == nil)
    #expect(sharedState.currentEpisodeID == top.id)
    #expect(sharedState.playbackStatus.playing)
  }

  @Test("next with an empty Up Next finishes the current episode and says nothing is left")
  func nextWithEmptyQueue() async throws {
    let current = try await Create.podcastEpisode()
    try await start(current)
    await #expect(throws: PlayAudioFailure.nothingToPlay) { try await next() }
    #expect(try await isFinished(current))
    #expect(sharedState.currentEpisodeID == nil)
    #expect(sharedState.playbackStatus.stopped)
  }

  @Test("next stops where Stop After This Episode says to")
  func nextStopsAfterEpisode() async throws {
    let (current, top) = try await Create.twoPodcastEpisodes()
    try await queue.append(top.id)
    try await start(current)
    sharedState.setStopAfterCurrentEpisode(true)
    await #expect(throws: PlayAudioFailure.stoppedAfterEpisode) { try await next() }
    #expect(try await isFinished(current))
    #expect(try await queuePosition(top) == 0)
    #expect(sharedState.currentEpisodeID == nil)
    #expect(sharedState.playbackStatus.stopped)

    try await next()
    #expect(sharedState.currentEpisodeID == top.id)
  }

  @Test("next says so when the episode that follows can't load")
  func nextFailsToLoad() async throws {
    let (current, top) = try await Create.twoPodcastEpisodes()
    try await queue.append(top.id)
    try await start(current)
    await episodeAssetLoader.respond(
      to: top.episode.mediaURL,
      error: TestError.assetLoadFailure(top)
    )
    await #expect(throws: PlayAudioFailure.unavailable) { try await next() }
    #expect(try await isFinished(current))
    #expect(try await queuePosition(top) == 0)
  }

  @Test("a newer request wins over a next that is still finishing the current episode")
  func nextSuperseded() async throws {
    let (current, top, other) = try await Create.threePodcastEpisodes()
    try await queue.append(top.id)
    try await start(current)
    let finishing = AsyncLatch<Void>()
    let resumed = AsyncLatch<Void>()
    fakeQueue.beforeNextEpisode {
      finishing.open()
      try await resumed.wait()
    }
    async let first: Void = next()
    try await finishing.wait()

    fakeRepo.podcastEpisodeFetchHold.holdNext(for: other.id)
    async let second = Container.shared.siriPlayback().play(.episode(other.id))
    // The newer request ends the first, which has nothing to tell anyone.
    try await first
    try await fakeRepo.podcastEpisodeFetchHold.awaitParked()
    resumed.open()
    for await currentID in sharedState.$currentEpisodeID.stream() where currentID == top.id {
      break
    }
    fakeRepo.podcastEpisodeFetchHold.release()

    #expect(await second == .played)
    #expect(try await isFinished(current))
    #expect(sharedState.currentEpisodeID == other.id)
    #expect(try await queuePosition(current) == nil)
    #expect(try await queuePosition(top) == 0)
  }

  // MARK: - Loading

  enum UnnamedRequest: CaseIterable {
    case next, resume, search
  }

  @Test(
    "a request made while an episode loads means that one, not the one it replaces",
    arguments: UnnamedRequest.allCases
  )
  func whileLoading(request: UnnamedRequest) async throws {
    let (replaced, selected) = try await Create.twoPodcastEpisodes()
    try await start(replaced)
    let loading = AsyncLatch<Void>()
    let loaded = AsyncLatch<Void>()
    await episodeAssetLoader.respond(to: selected.episode.mediaURL) { _ in
      loading.open()
      try await loaded.wait()
      return (true, CMTime.seconds(30))
    }
    let selection = Task { try await playManager.play(selected) }
    try await loading.wait()
    #expect(sharedState.currentEpisodeID == nil)

    if request == .search {
      let found = try await AudioSearchQuery().values(for: AudioSearch(criteria: .unspecified))
      guard case .episode(let episode) = found.first else {
        Issue.record("Expected an episode")
        return
      }
      #expect(episode.id == Int(selected.id.rawValue))
      loaded.open()
      try await selection.valueUnlessCancelled()
    } else {
      await episodeAssetLoader.respond(
        to: selected.episode.mediaURL,
        data: (true, CMTime.seconds(30))
      )
      if request == .next { try await next() } else { try await resume() }
      // The newer request ends the selection.
      await #expect(throws: (any Error).self) { try await selection.valueUnlessCancelled() }
    }
    #expect(sharedState.currentEpisodeID == selected.id)
    #expect(try await !isFinished(replaced))
    #expect(try await queuePosition(replaced) == 0)
    #expect(try await queuePosition(selected) == nil)
  }

  enum ReplacedEpisode: CaseIterable {
    case playing, notLoaded, awaitingRecovery
  }

  @Test(
    "a request made before a load clears the episode it replaces means the one loading",
    arguments: ReplacedEpisode.allCases,
    [UnnamedRequest.next, .resume]
  )
  func beforeReplacing(_ state: ReplacedEpisode, request: UnnamedRequest) async throws {
    let (replaced, selected) = try await Create.twoPodcastEpisodes()
    switch state {
    case .playing:
      try await start(replaced)
    case .notLoaded:
      sharedState.currentEpisodeID = replaced.id
      refuseActivation()
      await Container.shared.appLauncher().prepareForPlayback()
      audioSession.activationError { $0 = nil }
      #expect(sharedState.onDeck == nil)
    case .awaitingRecovery:
      await failLaunchRestore(of: replaced)
    }
    // The selection stops at its recovery lookup, or else at its first audio session attempt.
    if state == .awaitingRecovery {
      fakeRepo.podcastEpisodeFetchHold.holdNext()
    } else {
      audioSession.configurationErrors([TestError.simulatedFailure])
    }
    let revision = playManager.playbackRequestRevision
    let selection = Task { try await playManager.play(selected) }
    for await changed in playManager.playbackRequests where changed != revision { break }
    if state == .awaitingRecovery {
      try await fakeRepo.podcastEpisodeFetchHold.awaitParked()
    }
    #expect(sharedState.currentEpisodeID == replaced.id)

    if request == .next { try await next() } else { try await resume() }
    #expect(try await !isFinished(replaced))
    #expect(try await queuePosition(replaced) == 0)
    #expect(try await queuePosition(selected) == nil)
    try #require(sharedState.currentEpisodeID == selected.id)
    fakeRepo.podcastEpisodeFetchHold.release()
    do {
      try await selection.valueUnlessCancelled()
    } catch is CancellationError {
      // The newer request ends the selection, which throws only if it was still looking.
    }
    #expect(sharedState.currentEpisodeID == selected.id)
  }

  @Test(
    "next ends a reload of the current episode, finishing it",
    arguments: [true, false],
    [true, false]
  )
  func whileReloading(isSiri: Bool, pausedFirst: Bool) async throws {
    let (current, top) = try await Create.twoPodcastEpisodes()
    try await queue.append(top.id)
    await failLaunchRestore(of: current)
    await episodeAssetLoader.respond(
      to: current.episode.mediaURL,
      data: (true, CMTime.seconds(30))
    )
    // The reload stops at its first audio session attempt.
    audioSession.configurationErrors([TestError.simulatedFailure])
    let sleeps = sleeper.pendingCount()
    let reload = Task { try await playManager.play(current) }
    try await sleeper.awaitSleepRequests(count: sleeps + 1)
    #expect(sharedState.onDeck?.id == current.id)
    if pausedFirst { await playManager.pause() }

    if isSiri { try await next() } else { await playManager.finishEpisode() }
    #expect(try await isFinished(current))
    #expect(try await queuePosition(current) == nil)
    #expect(try await queuePosition(top) == nil)
    try #require(sharedState.currentEpisodeID == top.id)
    try await PlayHelpers.awaitStatus(.playing)
    do {
      try await reload.valueUnlessCancelled()
    } catch is CancellationError {
      // The reload throws or reports that it was superseded.
    }
    #expect(sharedState.currentEpisodeID == top.id)
  }

  // MARK: - Resume

  @Test(
    "resume plays the current episode, paused or restored by a launch",
    arguments: [true, false]
  )
  func resumeCurrent(launched: Bool) async throws {
    let (current, top) = try await Create.twoPodcastEpisodes()
    try await queue.append(top.id)
    if launched {
      sharedState.currentEpisodeID = current.id
    } else {
      try await start(current)
      await playManager.pause()
      try await PlayHelpers.awaitStatus(.paused)
    }
    try await resume()
    #expect(sharedState.currentEpisodeID == current.id)
    #expect(sharedState.playbackStatus.playing)
    #expect(try await !isFinished(current))
    #expect(try await queuePosition(top) == 0)
  }

  // MARK: - No Current Episode

  @Test("either phrase plays the top of Up Next when nothing is current", arguments: [true, false])
  func onlyUpNext(isNext: Bool) async throws {
    let (top, later) = try await Create.twoPodcastEpisodes()
    try await queue.append([top.id, later.id])
    if isNext { try await next() } else { try await resume() }
    #expect(sharedState.currentEpisodeID == top.id)
    #expect(sharedState.playbackStatus.playing)
    #expect(try await !isFinished(top))
    #expect(try await queuePosition(later) == 0)
  }

  @Test("either phrase, and a request that names nothing, say so when there is nothing to play")
  func nothingToPlay() async throws {
    _ = try await Create.podcastEpisode()
    await #expect(throws: PlayAudioFailure.nothingToPlay) { try await next() }
    await #expect(throws: PlayAudioFailure.nothingToPlay) { try await resume() }
    await #expect(throws: PlayAudioFailure.nothingToPlay) {
      _ = try await AudioSearchQuery().values(for: AudioSearch(criteria: .unspecified))
    }
    #expect(sharedState.currentEpisodeID == nil)
    #expect(
      String(localized: PlayAudioFailure.nothingToPlay.localizedStringResource)
        .contains("nothing to play")
    )
  }
}
