// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import IdentifiedCollections
import Intents
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing
import UIKit

@testable import PodHaven

@Suite("of Siri media playback", .container)
@MainActor struct SiriMediaPlaybackTests {
  private func seed(_ episodes: [UnsavedEpisode]) async throws -> [PodcastEpisode] {
    Container.shared.appDB().startSiriCatalog(Container.shared.siriCatalogFile())
    let series = try await Container.shared.repo()
      .insertSeries(
        UnsavedPodcastSeries(
          unsavedPodcast: try Create.unsavedPodcast(title: "A saved show"),
          unsavedEpisodes: episodes
        )
      )
    return series.episodes.map { PodcastEpisode(podcast: series.podcast, episode: $0) }
  }

  private func perform(_ intent: INPlayMediaIntent) async throws -> Int {
    let delegate: any UIApplicationDelegate = AppDelegate()
    let handler = try #require(
      delegate.application?(UIApplication.shared, handlerFor: intent)
        as? any INPlayMediaIntentHandling
    )
    return await withCheckedContinuation { continuation in
      handler.handle(intent: intent) { response in
        continuation.resume(returning: response.code.rawValue)
      }
    }
  }

  @Test("neither the built app nor its Siri extension needs an unlock to play")
  func builtLockedPhoneAccess() throws {
    let app = try #require(Bundle.main.infoDictionary)
    #expect(app["INIntentsSupported"] as? [String] == ["INPlayMediaIntent"])
    #expect(app["INIntentsRestrictedWhileLocked"] as? [String] == [])
    #expect(app["INIntentsRestrictedWhileProtectedDataUnavailable"] as? [String] == [])

    let plugIns = try #require(Bundle.main.builtInPlugInsURL)
    let siriExtension = try #require(
      Bundle(url: plugIns.appendingPathComponent("PodHavenIntents.appex"))
    )
    let declaration = try #require(
      siriExtension.object(forInfoDictionaryKey: "NSExtension") as? [String: Any]
    )
    let attributes = try #require(declaration["NSExtensionAttributes"] as? [String: Any])
    #expect(attributes["IntentsSupported"] as? [String] == ["INPlayMediaIntent"])
    #expect(attributes["IntentsRestrictedWhileLocked"] as? [String] == [])
    #expect(attributes["IntentsRestrictedWhileProtectedDataUnavailable"] as? [String] == [])
  }

  @Test("a named saved episode starts through shared cold playback without CarPlay")
  func coldPlayback() async throws {
    let episodes = try await seed([Create.unsavedEpisode(title: "A named episode")])
    let result = try await perform(SiriTestIntent.named("A named episode", type: .podcastEpisode))
    #expect(result == INPlayMediaIntentResponseCode.success.rawValue)
    #expect(Container.shared.sharedState().currentEpisodeID == episodes[0].id)
    #expect(Container.shared.sharedState().playbackStatus.playing)
    #expect(await Container.shared.playManager().settledOnDeckID == episodes[0].id)
  }

  @Test(
    "a cold Siri handoff waits for the pending launch catalog publication",
    .timeLimit(.minutes(5))
  )
  func pendingLaunchPublication() async throws {
    let series = try await Container.shared.repo()
      .insertSeries(
        UnsavedPodcastSeries(
          unsavedPodcast: try Create.unsavedPodcast(title: "A saved show"),
          unsavedEpisodes: [try Create.unsavedEpisode(title: "A launch episode")]
        )
      )
    let storage = FakeSiriCatalogStorage()
    defer { storage.release() }
    Container.shared.appDB()
      .startSiriCatalog(
        storage.catalogFile(at: Container.shared.siriCatalogFile().url)
      )
    try await storage.catalogWriteHeld.wait()
    let intent = SiriTestIntent.named("A launch episode", type: .podcastEpisode)
    let delegate: any UIApplicationDelegate = AppDelegate()
    let handler = try #require(
      delegate.application?(UIApplication.shared, handlerFor: intent) as? SiriMediaIntentHandler
    )
    let responses = ThreadSafe<[Int]>([])
    let responded = AsyncLatch<Void>()
    let waitingForLaunch = AsyncLatch<Void>()
    let onCapture: @Sendable (LogCapture.Captured) -> Void = { captured in
      if captured.message == "Waiting for the launch Siri catalog publication" {
        waitingForLaunch.open()
      }
    }
    try await LogCapture.withSink(onCapture: onCapture) { _ in
      handler.handle(intent: intent) { response in
        responses { $0.append(response.code.rawValue) }
        responded.open()
      }
      try await waitingForLaunch.wait()
    }
    #expect(responses().isEmpty)
    storage.release()
    try await responded.wait()
    #expect(responses() == [INPlayMediaIntentResponseCode.success.rawValue])
    #expect(Container.shared.sharedState().currentEpisodeID == series.episodes[0].id)
  }

  @Test("explicit play resumes the paused current item without another asset load")
  func currentResume() async throws {
    let episodes = try await seed([
      Create.unsavedEpisode(title: "A paused episode", currentTime: .seconds(24))
    ])
    await Container.shared.appLauncher().prepareForPlayback()
    try await Container.shared.playManager().load(episodes[0])
    try await PlayHelpers.waitFor(.paused)
    let originalTime = Container.shared.sharedState().onDeck?.currentTime
    #expect(
      try await perform(SiriTestIntent.named("A paused episode"))
        == INPlayMediaIntentResponseCode.success.rawValue
    )
    #expect(
      await Container.shared.fakeEpisodeAssetLoader()
        .responseCount(for: episodes[0].episode.mediaURL) == 1
    )
    #expect(Container.shared.sharedState().onDeck?.currentTime == originalTime)
    #expect(Container.shared.sharedState().playbackStatus.playing)
  }

  @Test("a podcast prefers its current unfinished episode over a newer episode")
  func podcastResume() async throws {
    let episodes = try await seed([
      Create.unsavedEpisode(title: "Older", pubDate: Date(timeIntervalSince1970: 1)),
      Create.unsavedEpisode(title: "Newer", pubDate: Date(timeIntervalSince1970: 2)),
    ])
    await Container.shared.appLauncher().prepareForPlayback()
    try await Container.shared.playManager().load(episodes[0])
    #expect(
      try await perform(SiriTestIntent.named("A saved show", type: .podcastShow))
        == INPlayMediaIntentResponseCode.success.rawValue
    )
    #expect(Container.shared.sharedState().currentEpisodeID == episodes[0].id)
  }

  @Test("a podcast selects newest unfinished media with stable ID ties")
  func podcastNewest() async throws {
    let date = Date(timeIntervalSince1970: 100)
    let episodes = try await seed([
      Create.unsavedEpisode(
        title: "Finished",
        pubDate: date.addingTimeInterval(100),
        finishDate: date
      ),
      Create.unsavedEpisode(title: "First tie", pubDate: date),
      Create.unsavedEpisode(title: "Second tie", pubDate: date),
    ])
    #expect(
      try await perform(SiriTestIntent.named("A saved show", type: .podcastShow))
        == INPlayMediaIntentResponseCode.success.rawValue
    )
    #expect(Container.shared.sharedState().currentEpisodeID == episodes[1].id)
  }

  @Test("an exhausted podcast fails accurately, while a named finished episode can replay")
  func finished() async throws {
    let episodes = try await seed([Create.unsavedEpisode(title: "Finished", finishDate: Date())])
    #expect(
      try await perform(SiriTestIntent.named("A saved show", type: .podcastShow))
        == INPlayMediaIntentResponseCode.failureNoUnplayedContent.rawValue
    )
    #expect(
      try await perform(SiriTestIntent.named("Finished", type: .podcastEpisode))
        == INPlayMediaIntentResponseCode.success.rawValue
    )
    #expect(Container.shared.sharedState().currentEpisodeID == episodes[0].id)
  }

  @Test(
    "a newer Siri request supersedes a suspended lookup and completes both callbacks once",
    .timeLimit(.minutes(5))
  )
  func overlappingRequests() async throws {
    let episodes = try await seed([
      Create.unsavedEpisode(title: "First"), Create.unsavedEpisode(title: "Second"),
    ])
    await Container.shared.appLauncher().prepareForPlayback()
    let repo = Container.shared.fakeRepo()
    repo.podcastEpisodeFetchHold.holdNext()
    let responses = ThreadSafe<[Int]>([])
    Container.shared.siriPlayback().handler
      .handle(intent: SiriTestIntent.named("First")) { response in
        responses { $0.append(response.code.rawValue) }
      }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    #expect(
      try await perform(SiriTestIntent.named("Second"))
        == INPlayMediaIntentResponseCode.success.rawValue
    )
    repo.podcastEpisodeFetchHold.release()
    #expect(responses() == [INPlayMediaIntentResponseCode.failure.rawValue])
    #expect(Container.shared.sharedState().currentEpisodeID == episodes[1].id)
    #expect(
      await Container.shared.fakeEpisodeAssetLoader()
        .responseCount(for: episodes[0].episode.mediaURL) == 0
    )
  }

  @Test(
    "remote pause cancels Siri while its catalog file is still pending",
    .timeLimit(.minutes(5))
  )
  func cancelPendingCatalog() async throws {
    let episodes = try await seed([Create.unsavedEpisode(title: "Pending catalog")])
    let original = Container.shared.siriCatalogFile()
    let opened = AsyncLatch<Void>()
    let release = AsyncStream<Void>.makeStream()
    defer { release.continuation.finish() }
    let file = SiriCatalogFile(
      url: original.url,
      openForReading: { url in
        opened.open()
        for await _ in release.stream { break }
        return try FileHandle(forReadingFrom: url)
      }
    )
    Container.shared.siriCatalogFile.context(.test) { file }.reset(.scope)
    let responses = ThreadSafe<[Int]>([])
    let responded = AsyncLatch<Void>()
    Container.shared.siriPlayback().handler
      .handle(intent: SiriTestIntent.named("Pending catalog")) { response in
        responses { $0.append(response.code.rawValue) }
        responded.open()
      }
    try await opened.wait()
    await Container.shared.playManager().pause()
    try await responded.wait()
    release.continuation.yield(())
    let journal = SiriResolutionJournal(
      url: original.url.deletingLastPathComponent()
        .appendingPathComponent("siri-app-resolutions.json"),
      sessionID: "test",
      version: "test",
      build: "test",
      commit: "test",
      process: "app"
    )
    try await Wait.until(
      { journal.read().last?.summary.phase == .finished },
      { "Canceled catalog operation did not finish" }
    )
    #expect(responses() == [INPlayMediaIntentResponseCode.failure.rawValue])
    #expect(
      await Container.shared.fakeEpisodeAssetLoader()
        .responseCount(for: episodes[0].episode.mediaURL) == 0
    )
  }

  @Test("remote pause cancels a pending Siri lookup", .timeLimit(.minutes(5)))
  func remoteCancellation() async throws {
    let episodes = try await seed([Create.unsavedEpisode(title: "Pending")])
    await Container.shared.appLauncher().prepareForPlayback()
    let repo = Container.shared.fakeRepo()
    repo.podcastEpisodeFetchHold.holdNext()
    let responses = ThreadSafe<[Int]>([])
    Container.shared.siriPlayback().handler
      .handle(intent: SiriTestIntent.named("Pending")) { response in
        responses { $0.append(response.code.rawValue) }
      }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    await Container.shared.playManager().pause()
    try await Wait.until({ responses().count == 1 }, { "Superseded callback did not finish" })
    repo.podcastEpisodeFetchHold.release()
    #expect(responses() == [INPlayMediaIntentResponseCode.failure.rawValue])
    #expect(
      await Container.shared.fakeEpisodeAssetLoader()
        .responseCount(for: episodes[0].episode.mediaURL) == 0
    )
  }

  @Test(
    "a stalled lookup times out once and cannot play when its result arrives late",
    .timeLimit(.minutes(5))
  )
  func timeout() async throws {
    let episodes = try await seed([Create.unsavedEpisode(title: "Slow")])
    await Container.shared.appLauncher().prepareForPlayback()
    let repo = Container.shared.fakeRepo()
    repo.podcastEpisodeFetchHold.holdNext()
    let responses = ThreadSafe<[Int]>([])
    Container.shared.siriPlayback().handler
      .handle(intent: SiriTestIntent.named("Slow")) { response in
        responses { $0.append(response.code.rawValue) }
      }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    let sleeper = Container.shared.fakeSleeper()
    try await sleeper.waitForSleepRequests(for: .seconds(30))
    await sleeper.advanceTime(by: .seconds(30))
    try await Wait.until({ responses().count == 1 }, { "Deadline did not complete the callback" })
    repo.podcastEpisodeFetchHold.release()
    #expect(responses() == [INPlayMediaIntentResponseCode.failure.rawValue])
    #expect(
      await Container.shared.fakeEpisodeAssetLoader()
        .responseCount(for: episodes[0].episode.mediaURL) == 0
    )
  }

  @Test("unavailable media returns failure rather than scheduled success")
  func unavailableMedia() async throws {
    let episodes = try await seed([Create.unsavedEpisode(title: "Unavailable")])
    await Container.shared.fakeEpisodeAssetLoader()
      .respond(to: episodes[0].episode.mediaURL, error: URLError(.cannotLoadFromNetwork))
    #expect(
      try await perform(SiriTestIntent.named("Unavailable"))
        == INPlayMediaIntentResponseCode.failure.rawValue
    )
    #expect(!Container.shared.sharedState().playbackStatus.playing)
  }

  @Test(
    "deletion during a suspended lookup invalidates the result before playback",
    .timeLimit(.minutes(5))
  )
  func staleDeletion() async throws {
    let episodes = try await seed([Create.unsavedEpisode(title: "Deleted while resolving")])
    await Container.shared.appLauncher().prepareForPlayback()
    let repo = Container.shared.fakeRepo()
    repo.podcastEpisodeFetchHold.holdNext()
    let responses = ThreadSafe<[Int]>([])
    Container.shared.siriPlayback().handler
      .handle(intent: SiriTestIntent.named("Deleted while resolving")) { response in
        responses { $0.append(response.code.rawValue) }
      }
    try await repo.podcastEpisodeFetchHold.awaitParked()
    try await Container.shared.podcastDeleter().delete(episodes[0].podcast.id)
    repo.podcastEpisodeFetchHold.release()
    try await Wait.until({ !responses().isEmpty }, { "Stale lookup did not complete" })
    #expect(responses() == [INPlayMediaIntentResponseCode.failure.rawValue])
    #expect(
      await Container.shared.fakeEpisodeAssetLoader()
        .responseCount(for: episodes[0].episode.mediaURL) == 0
    )
  }

  @Test("the main app accepts Siri media background handoff")
  func backgroundHandoff() throws {
    let delegate: any UIApplicationDelegate = AppDelegate()
    let intent = INPlayMediaIntent(
      mediaItems: nil,
      mediaContainer: nil,
      playShuffled: nil,
      playbackRepeatMode: .unknown,
      resumePlayback: nil,
      playbackQueueLocation: .unknown,
      playbackSpeed: nil,
      mediaSearch: nil
    )
    let handler = delegate.application?(UIApplication.shared, handlerFor: intent)
    #expect(handler is any INPlayMediaIntentHandling, "Missing Siri media handler")
  }

  @Test(
    "an episode that ends with nothing to follow leaves a Siri request resolving",
    .timeLimit(.minutes(5))
  )
  func endWithNothingToFollowKeepsResolvingRequest() async throws {
    let (endingEpisode, requestedEpisode) = try await Create.twoPodcastEpisodes()
    let playManager = Container.shared.playManager()
    let repo = Container.shared.fakeRepo()
    let sharedState = Container.shared.sharedState()
    await Container.shared.appLauncher().prepareForPlayback()
    try await playManager.play(endingEpisode)

    repo.podcastEpisodeFetchHold.holdNext(for: requestedEpisode.id)
    async let request = Container.shared.siriPlayback().play(.episode(requestedEpisode.id))
    try await repo.podcastEpisodeFetchHold.awaitParked()
    Container.shared.fakeAVPlayer().finishEpisode()
    try await PlayHelpers.awaitStatus(.stopped)
    #expect(sharedState.onDeck == nil)
    repo.podcastEpisodeFetchHold.release()

    #expect(await request == .played)
    #expect(sharedState.onDeck?.id == requestedEpisode.id)
  }
}
