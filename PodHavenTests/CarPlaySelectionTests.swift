// Copyright Justin Bishop, 2026

import AVFoundation
import CarPlay
import FactoryKit
import FactoryTesting
import Foundation
import Semaphore
import Testing

@testable import PodHaven

@Suite("of CarPlay selection tests", .container)
@MainActor struct CarPlaySelectionTests {
  private func connect(_ episodes: [PodcastEpisode]) async throws -> (
    CarPlayCoordinator, FakeCarPlayInterfaceController, [CPListItem]
  ) {
    await Container.shared.appLauncher().prepareForPlayback()
    for episode in episodes { try await Container.shared.queue().append(episode.id) }
    let coordinator = Container.shared.carPlayCoordinator()
    let controller = FakeCarPlayInterfaceController()
    coordinator.connect(controller)
    controller.completions[0](true, nil)
    let root = try #require(controller.roots.first as? CPTabBarTemplate)
    let list = try #require(root.templates.first as? CPListTemplate)
    try await Wait.until(
      { await list.itemCount == episodes.count },
      { "Missing selectable queue rows" }
    )
    return (
      coordinator, controller, list.sections.flatMap(\.items).compactMap { $0 as? CPListItem }
    )
  }

  @Test(
    "duplicate taps share lookup and playback and finish both callbacks once",
    .timeLimit(.minutes(5))
  )
  func duplicates() async throws {
    let episode = try await Create.podcastEpisode()
    let (coordinator, controller, rows) = try await connect([episode])
    defer { coordinator.disconnect(controller) }
    let repo = Container.shared.repo() as! FakeRepo
    repo.podcastEpisodeFetchHold.holdNext()
    let count = ThreadSafe(0)
    let firstCompleted = AsyncLatch<Void>()
    let secondCompleted = AsyncLatch<Void>()
    let row = rows[0]
    let handler = try #require(row.handler)
    handler(row) {
      count { $0 += 1 }
      firstCompleted.open()
    }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    handler(row) {
      count { $0 += 1 }
      secondCompleted.open()
    }
    #expect(count() == 0)
    repo.podcastEpisodeFetchHold.release()
    try await firstCompleted.wait()
    try await secondCompleted.wait()
    #expect(count() == 2, "Both callbacks must complete once")
    #expect(controller.pushed.count == 1)
    #expect(controller.topTemplate === CPNowPlayingTemplate.shared)
    #expect(
      await Container.shared.fakeEpisodeAssetLoader().responseCount(for: episode.episode.mediaURL)
        == 1
    )
    #expect(Container.shared.sharedState().currentEpisodeID == episode.id)
    #expect(controller.alerts.isEmpty)
  }

  @Test(
    "newer selection wins when the old repository lookup finishes last",
    .timeLimit(.minutes(5))
  )
  func reversedLookup() async throws {
    let first = try await Create.podcastEpisode()
    let second = try await Create.podcastEpisode()
    let (coordinator, controller, rows) = try await connect([first, second])
    defer { coordinator.disconnect(controller) }
    let repo = Container.shared.repo() as! FakeRepo
    repo.podcastEpisodeFetchHold.holdNext()
    let old = ThreadSafe(0)
    let latest = ThreadSafe(0)
    let latestCompleted = AsyncLatch<Void>()
    rows[0].handler?(rows[0]) { old { $0 += 1 } }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    rows[1].handler?(rows[1]) {
      latest { $0 += 1 }
      latestCompleted.open()
    }
    try await latestCompleted.wait()
    #expect(latest() == 1, "Newer selection must finish once")
    #expect(old() == 1)
    repo.podcastEpisodeFetchHold.release()
    #expect(
      await Container.shared.fakeEpisodeAssetLoader().responseCount(for: first.episode.mediaURL)
        == 0
    )
    #expect(Container.shared.sharedState().currentEpisodeID == second.id)
    #expect(controller.pushed.count == 1)
    #expect(controller.alerts.isEmpty)
  }

  @Test("a newer phone play request wins over a pending CarPlay lookup", .timeLimit(.minutes(5)))
  func phoneDuringLookup() async throws {
    let first = try await Create.podcastEpisode()
    let phone = try await Create.podcastEpisode()
    let (coordinator, controller, rows) = try await connect([first])
    defer { coordinator.disconnect(controller) }
    let repo = Container.shared.repo() as! FakeRepo
    repo.podcastEpisodeFetchHold.holdNext()
    let count = ThreadSafe(0)
    rows[0].handler?(rows[0]) { count { $0 += 1 } }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    try await Container.shared.playManager().play(phone)
    repo.podcastEpisodeFetchHold.release()
    try await Wait.until({ count() == 1 }, { "Superseded callback must complete" })
    #expect(Container.shared.sharedState().currentEpisodeID == phone.id)
    #expect(controller.pushed.isEmpty)
    #expect(controller.alerts.isEmpty)
    #expect(
      await Container.shared.fakeEpisodeAssetLoader().responseCount(for: first.episode.mediaURL)
        == 0
    )
  }

  @Test(
    "remote toggle supersedes a pending CarPlay lookup",
    .timeLimit(.minutes(5)),
    arguments: [false, true]
  )
  func toggleDuringLookup(playing: Bool) async throws {
    let selected = try await Create.podcastEpisode()
    let current = try await Create.podcastEpisode()
    let (coordinator, controller, rows) = try await connect([selected])
    defer { coordinator.disconnect(controller) }
    let player = Container.shared.playManager()
    try await player.load(current)
    if playing { await player.play() }
    try await PlayHelpers.waitFor(playing ? .playing : .paused)
    let repo = Container.shared.repo() as! FakeRepo
    repo.podcastEpisodeFetchHold.holdNext()
    let count = ThreadSafe(0)
    rows[0].handler?(rows[0]) { count { $0 += 1 } }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    do {
      Container.shared.commandCenterStream().continuation.yield(.togglePlayPause)
      try await PlayHelpers.waitFor(playing ? .paused : .playing)
      try await Wait.until(
        { count() == 1 },
        { "Remote toggle must promptly complete the superseded CarPlay callback" }
      )
    } catch {
      repo.podcastEpisodeFetchHold.release()
      throw error
    }
    #expect(Container.shared.sharedState().currentEpisodeID == current.id)
    #expect(controller.pushed.isEmpty)
    #expect(controller.alerts.isEmpty)
    repo.podcastEpisodeFetchHold.release()
    #expect(
      await Container.shared.fakeEpisodeAssetLoader().responseCount(for: selected.episode.mediaURL)
        == 0
    )
  }

  @Test(
    "disconnect completes pending lookup without playing or navigating on reconnect",
    .timeLimit(.minutes(5))
  )
  func disconnectLookup() async throws {
    let episode = try await Create.podcastEpisode()
    let (coordinator, oldController, rows) = try await connect([episode])
    let repo = Container.shared.repo() as! FakeRepo
    repo.podcastEpisodeFetchHold.holdNext()
    let count = ThreadSafe(0)
    let oldHandler = try #require(rows[0].handler)
    oldHandler(rows[0]) { count { $0 += 1 } }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    coordinator.disconnect(oldController)
    #expect(count() == 1)
    #expect(rows[0].handler == nil)
    let replacement = FakeCarPlayInterfaceController()
    coordinator.connect(replacement)
    replacement.completions[0](true, nil)
    defer { coordinator.disconnect(replacement) }
    repo.podcastEpisodeFetchHold.release()
    #expect(
      await Container.shared.fakeEpisodeAssetLoader().responseCount(for: episode.episode.mediaURL)
        == 0
    )
    #expect(oldController.pushed.isEmpty)
    #expect(replacement.pushed.isEmpty)
  }

  @Test("deleted selection completes with a native error")
  func deletion() async throws {
    let episode = try await Create.podcastEpisode()
    let (coordinator, controller, rows) = try await connect([episode])
    defer { coordinator.disconnect(controller) }
    let row = rows[0]
    let handler = try #require(row.handler)
    _ = try await Container.shared.repo().deletePodcast(episode.podcast.id)
    let count = ThreadSafe(0)
    handler(row) { count { $0 += 1 } }
    try await Wait.until({ count() == 1 }, { "Deleted selection must complete" })
    #expect(controller.alerts.count == 1)
    #expect(controller.pushed.isEmpty)
  }

  @Test(
    "failed media and refused audio activation complete with a native error",
    .timeLimit(.minutes(5)),
    arguments: [false, true]
  )
  func loadFailure(refuseAudio: Bool) async throws {
    let episode = try await Create.podcastEpisode()
    let (coordinator, controller, rows) = try await connect([episode])
    defer { coordinator.disconnect(controller) }
    if refuseAudio {
      PlayHelpers.failAudioSessionConfiguration(with: URLError(.cannotLoadFromNetwork))
    } else {
      await Container.shared.fakeEpisodeAssetLoader()
        .respond(to: episode.episode.mediaURL, error: URLError(.cannotLoadFromNetwork))
    }
    let count = ThreadSafe(0)
    let completed = AsyncLatch<Void>()
    rows[0].handler?(rows[0]) {
      count { $0 += 1 }
      completed.open()
    }
    if refuseAudio { try await PlayHelpers.advanceAudioSessionRetryBackoff() }
    try await completed.wait()
    #expect(count() == 1, "Failed selection must complete once")
    #expect(controller.alerts.count == 1)
    #expect(controller.pushed.isEmpty)
  }

  @Test(
    "stalled lookup reaches a bounded retry state and ignores late success",
    .timeLimit(.minutes(5))
  )
  func deadline() async throws {
    let episode = try await Create.podcastEpisode()
    let (coordinator, controller, rows) = try await connect([episode])
    defer { coordinator.disconnect(controller) }
    let repo = Container.shared.repo() as! FakeRepo
    repo.podcastEpisodeFetchHold.holdNext()
    let sleeper = Container.shared.sleeper() as! FakeSleeper
    let count = ThreadSafe(0)
    rows[0].handler?(rows[0]) { count { $0 += 1 } }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    try await sleeper.waitForSleepRequests(for: .seconds(30))
    await sleeper.advanceTime(by: .seconds(30))
    try await Wait.until({ count() == 1 }, { "Deadline must finish the spinner" })
    #expect(controller.alerts.count == 1)
    #expect(rows[0].handler != nil)
    repo.podcastEpisodeFetchHold.release()
    #expect(
      await Container.shared.fakeEpisodeAssetLoader().responseCount(for: episode.episode.mediaURL)
        == 0
    )
    #expect(controller.pushed.isEmpty)
  }

  @Test("disconnect after playback handoff leaves shared playback running", .timeLimit(.minutes(5)))
  func disconnectLoad() async throws {
    let episode = try await Create.podcastEpisode()
    let (coordinator, controller, rows) = try await connect([episode])
    let gate = AsyncSemaphore(value: 0)
    let entered = AsyncLatch<Void>()
    await Container.shared.fakeEpisodeAssetLoader()
      .respond(to: episode.episode.mediaURL) { _ in
        entered.open()
        await gate.wait()
        return (true, .seconds(60))
      }
    let count = ThreadSafe(0)
    rows[0].handler?(rows[0]) { count { $0 += 1 } }
    try await entered.wait()
    coordinator.disconnect(controller)
    #expect(count() == 1)
    gate.signal()
    try await PlayHelpers.awaitStatus(.playing)
    #expect(Container.shared.sharedState().currentEpisodeID == episode.id)
    #expect(controller.pushed.isEmpty)
    #expect(controller.alerts.isEmpty)
    #expect(count() == 1)
  }
  @Test(
    "a callback retained by the system after disconnect cannot start playback",
    .timeLimit(.minutes(5))
  )
  func retainedHandlerAfterDisconnect() async throws {
    let episode = try await Create.podcastEpisode()
    let (coordinator, controller, rows) = try await connect([episode])
    let handler = try #require(rows[0].handler)
    let repo = Container.shared.repo() as! FakeRepo
    repo.podcastEpisodeFetchHold.holdNext()
    let count = ThreadSafe(0)
    handler(rows[0]) { count { $0 += 1 } }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    coordinator.disconnect(controller)
    handler(rows[0]) { count { $0 += 1 } }
    try await Wait.until({ count() == 2 }, { "Disconnected callbacks must finish" })
    repo.podcastEpisodeFetchHold.release()
    #expect(
      await Container.shared.fakeEpisodeAssetLoader().responseCount(for: episode.episode.mediaURL)
        == 0
    )
    #expect(Container.shared.sharedState().currentEpisodeID == nil)
  }
  @Test(
    "a new phone request promptly completes the older CarPlay spinner during a stalled load",
    .timeLimit(.minutes(5))
  )
  func phoneDuringLoad() async throws {
    let episode = try await Create.podcastEpisode()
    let phone = try await Create.podcastEpisode()
    let (coordinator, controller, rows) = try await connect([episode])
    defer { coordinator.disconnect(controller) }
    let gate = AsyncSemaphore(value: 0)
    defer { gate.signal() }
    let entered = AsyncLatch<Void>()
    await Container.shared.fakeEpisodeAssetLoader()
      .respond(to: episode.episode.mediaURL) { _ in
        entered.open()
        await gate.wait()
        throw URLError(.cannotLoadFromNetwork)
      }
    let count = ThreadSafe(0)
    rows[0].handler?(rows[0]) { count { $0 += 1 } }
    try await entered.wait()
    try await Container.shared.playManager().play(phone)
    try await Wait.until(
      { count() == 1 },
      { "New phone request must promptly finish the old spinner" }
    )
    gate.signal()
    #expect(Container.shared.sharedState().currentEpisodeID == phone.id)
    #expect(controller.pushed.isEmpty)
    #expect(controller.alerts.isEmpty)
  }

  @Test(
    "a selection superseded while its episode settles neither navigates nor shows an error",
    .timeLimit(.minutes(5))
  )
  func supersededWhileSettling() async throws {
    let first = try await Create.podcastEpisode()
    let second = try await Create.podcastEpisode()
    let (coordinator, controller, rows) = try await connect([first, second])
    defer { coordinator.disconnect(controller) }
    let repo = Container.shared.repo() as! FakeRepo
    let count = ThreadSafe(0)
    let secondCompleted = AsyncLatch<Void>()
    let interleaved = AsyncLatch<Void>()
    let selectSecond: @MainActor () -> Void = {
      repo.podcastEpisodeFetchHold.hold()
      rows[1].handler?(rows[1]) { secondCompleted.open() }
    }
    // The first selection's load calls `play()` on the main actor and returns through
    // `PlayActor` to the main actor, which hops to `PlayActor` for `settledOnDeckID` and back.
    // Started inside `play()`, each hop of `alternate` queues behind the selection's matching
    // hop, so the second selection lands while the first awaits `settledOnDeckID`, and
    // `interleaved` opens once the first has resumed.
    (Container.shared.avPlayer() as! FakeAVPlayer).beforeNextPlay = {
      Task { @PlayActor in
        await Self.alternate([{}, selectSecond, {}])
        interleaved.open()
      }
    }
    rows[0].handler?(rows[0]) { count { $0 += 1 } }
    try await interleaved.wait()
    #expect(count() == 1, "The superseded selection must complete once")
    #expect(controller.pushed.isEmpty, "The superseded selection must not open Now Playing")
    #expect(controller.alerts.isEmpty)
    repo.podcastEpisodeFetchHold.release()
    try await secondCompleted.wait()
    #expect(Container.shared.sharedState().currentEpisodeID == second.id)
    #expect(controller.pushed.count == 1)
    #expect(controller.alerts.isEmpty)
  }

  // Runs each step on the main actor, returning to `PlayActor` before the next.
  @PlayActor private static func alternate(_ steps: [@MainActor () -> Void]) async {
    for step in steps { await step() }
  }

  @Test(
    "a stalled accepted load ends its spinner at the deadline without stale navigation",
    .timeLimit(.minutes(5))
  )
  func stalledMediaDeadline() async throws {
    let episode = try await Create.podcastEpisode()
    let (coordinator, controller, rows) = try await connect([episode])
    defer { coordinator.disconnect(controller) }
    let gate = AsyncSemaphore(value: 0)
    defer { gate.signal() }
    let entered = AsyncLatch<Void>()
    await Container.shared.fakeEpisodeAssetLoader()
      .respond(to: episode.episode.mediaURL) { _ in
        entered.open()
        await gate.wait()
        return (true, .seconds(60))
      }
    let count = ThreadSafe(0)
    rows[0].handler?(rows[0]) { count { $0 += 1 } }
    try await entered.wait()
    let sleeper = Container.shared.sleeper() as! FakeSleeper
    try await sleeper.waitForSleepRequests(for: .seconds(30))
    await sleeper.advanceTime(by: .seconds(30))
    try await Wait.until({ count() == 1 }, { "Stalled media must not leave a permanent spinner" })
    #expect(controller.alerts.count == 1)
    gate.signal()
    try await PlayHelpers.awaitStatus(.playing)
    #expect(controller.pushed.isEmpty)
    #expect(count() == 1)
  }

}
