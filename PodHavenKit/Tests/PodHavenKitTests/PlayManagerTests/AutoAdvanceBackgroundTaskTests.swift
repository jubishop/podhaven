// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import Logging
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Semaphore
import Testing

@Suite("of automatic advancement background task tests", .container, .timeLimit(.minutes(5)))
@MainActor struct AutoAdvanceBackgroundTaskTests {
  enum Exit: CaseIterable { case stopAfterCurrentEpisode, noReplacement, loadFailure }
  enum NewerRequest: CaseIterable { case pause, stop, load, play }

  @DynamicInjected(\.fakeEpisodeAssetLoader) private var episodeAssetLoader
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.stateManager) private var stateManager
  @DynamicInjected(\.userSettings) private var userSettings
  @DynamicInjected(\.fakeBackgroundTasks) private var backgroundTasks
  private var avPlayer: FakeAVPlayer { Container.shared.fakeAVPlayer() }

  private nonisolated static let taskName = "autoAdvance"

  init() async throws {
    stateManager.start()
  }

  @Test("automatic advancement holds one background task until the remote next episode plays")
  func holdsTaskUntilNextEpisodePlays() async throws {
    let (currentEpisode, nextEpisode) = try await Create.twoPodcastEpisodes()
    let fakeRepo = try #require(repo as? FakeRepo)
    try await queue.unshift(nextEpisode.id)
    try await startPlaying(currentEpisode)

    let heldWhileMarking = ThreadSafe<[String]?>(nil)
    await fakeRepo.afterNextMarkFinished { @MainActor [backgroundTasks] _ in
      heldWhileMarking(backgroundTasks.heldTasks.map(\.name))
    }
    let finishLoading = await episodeAssetLoader.waitRespond(to: nextEpisode.episode.mediaURL)
    avPlayer.queuePlayStatuses([.waitingToPlayAtSpecifiedRate])
    avPlayer.finishEpisode()

    try await PlayHelpers.waitFor(.loading(nextEpisode.episode.title))
    let task = try autoAdvanceTask()
    #expect(heldWhileMarking() == [Self.taskName])
    #expect(task.isHeld)

    finishLoading.signal()
    try await PlayHelpers.awaitStatus(.waiting)
    #expect(task.isHeld)

    avPlayer.resumePlayback()
    try await PlayHelpers.waitFor(.playing)
    try await waitForEnd(of: task)
    #expect(backgroundTasks.tasks(named: Self.taskName).count == 1)
  }

  @Test("advancing while playing ends the background task once the next episode plays")
  func advancingWhilePlayingEndsTaskWhenNextEpisodePlays() async throws {
    let (currentEpisode, nextEpisode) = try await Create.twoPodcastEpisodes()
    try await queue.unshift(nextEpisode.id)
    try await startPlaying(currentEpisode)

    await playManager.finishEpisode()

    #expect(sharedState.playbackStatus == .playing)
    let task = try autoAdvanceTask()
    try await waitForEnd(of: task)
    #expect(backgroundTasks.tasks(named: Self.taskName).count == 1)
  }

  @Test(
    "automatic advancement ends its background task when it stops without playback",
    arguments: Exit.allCases
  )
  func endsTaskWithoutPlayback(exit: Exit) async throws {
    let (currentEpisode, nextEpisode) = try await Create.twoPodcastEpisodes()
    try await startPlaying(currentEpisode)
    switch exit {
    case .stopAfterCurrentEpisode:
      try await queue.unshift(nextEpisode.id)
      sharedState.setStopAfterCurrentEpisode(true)
    case .noReplacement:
      userSettings.$autoPlayTopRecommendationWhenQueueEmpty.new(false)
    case .loadFailure:
      try await queue.unshift(nextEpisode.id)
      await episodeAssetLoader.respond(
        to: nextEpisode.episode.mediaURL,
        error: TestError.assetLoadFailure(nextEpisode)
      )
    }

    avPlayer.finishEpisode()

    try await PlayHelpers.awaitStatus(.stopped)
    try await waitForEnd(of: try autoAdvanceTask())
  }

  @Test("a newer load during automatic loading ends the background task")
  func newerLoadDuringAutomaticLoadEndsTask() async throws {
    let (currentEpisode, nextEpisode, selectedEpisode) = try await Create.threePodcastEpisodes()
    try await queue.unshift(nextEpisode.id)
    try await startPlaying(currentEpisode)
    let finishLoading = await episodeAssetLoader.waitRespond(to: nextEpisode.episode.mediaURL)
    defer { finishLoading.signal() }

    avPlayer.finishEpisode()
    try await PlayHelpers.waitFor(.loading(nextEpisode.episode.title))
    let task = try autoAdvanceTask()

    try await playManager.load(selectedEpisode)

    try await PlayHelpers.waitForOnDeck(selectedEpisode)
    try await waitForEnd(of: task)
    #expect(backgroundTasks.tasks(named: Self.taskName).count == 1)
  }

  @Test(
    "a newer request while the next episode buffers ends the background task",
    arguments: NewerRequest.allCases
  )
  func newerRequestWhileBufferingEndsTask(request: NewerRequest) async throws {
    let (currentEpisode, nextEpisode, selectedEpisode) = try await Create.threePodcastEpisodes()
    try await queue.unshift(nextEpisode.id)
    try await startPlaying(currentEpisode)
    avPlayer.queuePlayStatuses([.waitingToPlayAtSpecifiedRate])

    avPlayer.finishEpisode()
    try await PlayHelpers.waitForOnDeck(nextEpisode)
    try await PlayHelpers.waitFor(.waiting)
    let task = try autoAdvanceTask()
    #expect(task.isHeld)

    switch request {
    case .pause: await playManager.pause()
    case .stop: await playManager.stop()
    case .load: try await playManager.load(selectedEpisode)
    case .play: try await playManager.play(selectedEpisode)
    }

    try await waitForEnd(of: task)
    #expect(backgroundTasks.tasks(named: Self.taskName).count == 1)
  }

  enum PauseRequest: CaseIterable { case pause, toggle }
  enum AdvancePhase: CaseIterable { case resolvingReplacement, loading }

  @Test(
    "a pause before the next episode plays leaves it paused and ends the background task",
    arguments: PauseRequest.allCases,
    AdvancePhase.allCases
  )
  func pauseBeforeNextEpisodePlaysCancelsPlayback(
    request: PauseRequest,
    phase: AdvancePhase
  ) async throws {
    let (currentEpisode, nextEpisode) = try await Create.twoPodcastEpisodes()
    let fakeQueue = try #require(queue as? FakeQueue)
    try await queue.unshift(nextEpisode.id)
    try await startPlaying(currentEpisode)
    let playCount = avPlayer.playCallCount

    let phaseStarted = AsyncSemaphore(value: 0)
    let finishPhase = AsyncSemaphore(value: 0)
    switch phase {
    case .resolvingReplacement:
      fakeQueue.beforeNextEpisode {
        phaseStarted.signal()
        await finishPhase.wait()
      }
    case .loading:
      await episodeAssetLoader.respond(to: nextEpisode.episode.mediaURL) { _ in
        phaseStarted.signal()
        await finishPhase.wait()
        return (true, CMTime.seconds(30))
      }
    }
    defer { finishPhase.signal() }

    avPlayer.finishEpisode()
    try await phaseStarted.waitUnlessCancelled()
    let task = try autoAdvanceTask()
    switch request {
    case .pause: await playManager.pause()
    case .toggle: await playManager.toggle()
    }
    finishPhase.signal()

    try await PlayHelpers.waitForOnDeck(nextEpisode)
    try await waitForEnd(of: task)
    #expect(sharedState.playbackStatus == .paused)
    #expect(avPlayer.timeControlStatus == .paused)
    #expect(avPlayer.playCallCount == playCount)
  }

  @Test(
    "a play after a pause before the next episode plays resumes it",
    arguments: AdvancePhase.allCases
  )
  func playAfterPauseBeforeNextEpisodePlaysResumesIt(phase: AdvancePhase) async throws {
    let (currentEpisode, nextEpisode) = try await Create.twoPodcastEpisodes()
    let fakeQueue = try #require(queue as? FakeQueue)
    try await queue.unshift(nextEpisode.id)
    try await startPlaying(currentEpisode)

    let phaseStarted = AsyncSemaphore(value: 0)
    let finishPhase = AsyncSemaphore(value: 0)
    switch phase {
    case .resolvingReplacement:
      fakeQueue.beforeNextEpisode {
        phaseStarted.signal()
        await finishPhase.wait()
      }
    case .loading:
      await episodeAssetLoader.respond(to: nextEpisode.episode.mediaURL) { _ in
        phaseStarted.signal()
        await finishPhase.wait()
        return (true, CMTime.seconds(30))
      }
    }
    defer { finishPhase.signal() }

    avPlayer.finishEpisode()
    try await phaseStarted.waitUnlessCancelled()
    let task = try autoAdvanceTask()
    await playManager.pause()
    await playManager.play()
    finishPhase.signal()

    try await PlayHelpers.waitForOnDeck(nextEpisode)
    try await PlayHelpers.waitFor(.playing)
    try await waitForEnd(of: task)
  }

  @Test("a newer automatic advancement replaces the background task of one still buffering")
  func newerAdvancementReplacesBufferingTask() async throws {
    let (currentEpisode, nextEpisode) = try await Create.twoPodcastEpisodes()
    userSettings.$autoPlayTopRecommendationWhenQueueEmpty.new(false)
    try await queue.unshift(nextEpisode.id)
    try await startPlaying(currentEpisode)
    avPlayer.queuePlayStatuses([.waitingToPlayAtSpecifiedRate])

    avPlayer.finishEpisode()
    try await PlayHelpers.waitForOnDeck(nextEpisode)
    try await PlayHelpers.waitFor(.waiting)
    let buffering = try autoAdvanceTask()

    await playManager.finishEpisode()

    let tasks = backgroundTasks.tasks(named: Self.taskName)
    try #require(tasks.count == 2)
    #expect(tasks[0] === buffering)
    try await waitForEnd(of: tasks[0])
    try await waitForEnd(of: tasks[1])
    #expect(sharedState.playbackStatus == .stopped)
  }

  @Test("expiration before playback logs the phase, and playback then settles the advancement")
  func expirationBeforePlaybackLogsPhaseOnce() async throws {
    let (currentEpisode, nextEpisode) = try await Create.twoPodcastEpisodes()
    try await queue.unshift(nextEpisode.id)

    try await LogCapture.withSink { sink in
      try await startPlaying(currentEpisode)
      let finishLoading = await episodeAssetLoader.waitRespond(to: nextEpisode.episode.mediaURL)

      avPlayer.finishEpisode()
      try await PlayHelpers.waitFor(.loading(nextEpisode.episode.title))
      let task = try autoAdvanceTask()

      backgroundTasks.expireAll()

      let warnings = sink.captured()
        .filter { $0.level == .warning && $0.message.contains("event=autoAdvanceExpired") }
        .map(\.message)
      try #require(warnings.count == 1)
      #expect(warnings[0].contains("phase=loading(\(nextEpisode.id))"))
      #expect(warnings[0].contains("elapsedSeconds="))
      #expect(!task.isHeld)

      finishLoading.signal()
      try await PlayHelpers.awaitStatus(.playing)
      try await Wait.until(
        {
          sink.captured().contains { $0.message.contains("event=autoAdvanceEnded reason=playing") }
        },
        { "Expected playback to settle the advancement whose background task expired" }
      )
    }
  }

  // MARK: - Helpers

  private func startPlaying(_ podcastEpisode: PodcastEpisode) async throws {
    PlayHelpers.setupCommandHandling()
    await playManager.start()
    try await playManager.load(podcastEpisode)
    try await PlayHelpers.play()
  }

  private func autoAdvanceTask() throws -> FakeBackgroundTasks.BackgroundTask {
    let tasks = backgroundTasks.tasks(named: Self.taskName)
    try #require(tasks.count == 1, "Expected one \(Self.taskName) task, got \(tasks.count)")
    return tasks[0]
  }

  private func waitForEnd(of task: FakeBackgroundTasks.BackgroundTask) async throws {
    try await task.awaitEnd()
    #expect(!task.isHeld)
    #expect(task.endCount == 1)
  }
}
