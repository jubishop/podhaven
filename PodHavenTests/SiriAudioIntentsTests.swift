// Copyright Justin Bishop, 2026

import CoreMedia
import FactoryKit
import Foundation
import Intents
import MediaIntents
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Tagged
import Testing
import UIKit

@testable import PodHaven

@Suite("of Siri's App Intents audio playback", .container, .timeLimit(.minutes(5)))
@MainActor struct SiriAudioIntentsTests {
  private var assetLoader: FakeEpisodeAssetLoader { Container.shared.fakeEpisodeAssetLoader() }
  private var playManager: PlayManager { Container.shared.playManager() }
  private var repo: FakeRepo { Container.shared.fakeRepo() }
  private var sharedState: SharedState { Container.shared.sharedState() }

  private func seed(_ episodes: [UnsavedEpisode]) async throws -> [PodcastEpisode] {
    Container.shared.appDB().startSiriCatalog(Container.shared.siriCatalogFile())
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(title: "A saved show"),
        unsavedEpisodes: episodes
      )
    )
    return series.episodes.map { PodcastEpisode(podcast: series.podcast, episode: $0) }
  }

  // Finds the one match for a name, then plays it, as Siri does.
  private func play(
    _ name: String,
    at location: AudioQueueLocation? = nil,
    attributes: Set<AudioPlaybackAttribute> = []
  ) async throws {
    let found = try await AudioSearchQuery()
      .values(for: AudioSearch(criteria: .searchQuery(name)))
    try #require(found.count == 1)
    try await play(found[0], at: location, attributes: attributes)
  }

  private func play(
    _ audio: PlayableAudio,
    at location: AudioQueueLocation? = nil,
    attributes: Set<AudioPlaybackAttribute> = []
  ) async throws {
    let intent = PlayAudioIntent()
    intent.audioEntity = audio
    intent.playbackAttributes = attributes
    intent.queueLocation = location
    _ = try await intent.perform()
  }

  private func responseCount(_ episode: PodcastEpisode) async -> Int {
    await Container.shared.fakeEpisodeAssetLoader().responseCount(for: episode.episode.mediaURL)
  }

  // MARK: - Finding

  @Test("a search lists podcasts and episodes, and nothing without a usable name")
  func search() async throws {
    let episodes = try await seed([Create.unsavedEpisode(title: "A saved show")])
    let found = try await AudioSearchQuery()
      .values(for: AudioSearch(criteria: .searchQuery("a saved show")))
    try #require(found.count == 2)
    guard case .podcast(let podcast) = found[0], case .episode(let episode) = found[1] else {
      Issue.record("Expected a podcast, then an episode")
      return
    }
    #expect(podcast.title == "A saved show")
    #expect(episode.id == Int(episodes[0].id.rawValue))
    #expect(episode.showName == "A saved show")

    let url = try #require(URL(string: "https://example.com/feed"))
    for criteria: AudioSearch.Criteria in [.searchQuery("missing"), .url([url])] {
      #expect(try await AudioSearchQuery().values(for: AudioSearch(criteria: criteria)).isEmpty)
    }
  }

  @Test("a request that names nothing plays the current episode, or else the top of Up Next")
  func unnamed() async throws {
    let episodes = try await seed([
      Create.unsavedEpisode(title: "Playing"), Create.unsavedEpisode(title: "Queued"),
    ])
    let playing = try #require(episodes.first { $0.title == "Playing" })
    let queued = try #require(episodes.first { $0.title == "Queued" })
    try await Container.shared.queue().append(queued.id)
    func playUnnamed() async throws {
      let found = try await AudioSearchQuery().values(for: AudioSearch(criteria: .unspecified))
      try #require(found.count == 1)
      try await play(found[0])
      #expect(sharedState.playbackStatus.playing)
    }

    try await playUnnamed()
    #expect(sharedState.currentEpisodeID == queued.id)

    try await play("playing")
    await Container.shared.playManager().pause()
    try await playUnnamed()
    #expect(sharedState.currentEpisodeID == playing.id)
  }

  @Test("entities are found again by ID, in order, without deleted ones")
  func entitiesByID() async throws {
    let episodes = try await seed([
      Create.unsavedEpisode(title: "First"), Create.unsavedEpisode(title: "Second"),
    ])
    let ids = episodes.map { Int($0.id.rawValue) }
    let found = try await PodcastEpisodeQuery().entities(for: [ids[1], 9_999, ids[0]])
    #expect(found.map(\.id) == [ids[1], ids[0]])
    let podcastID = Int(episodes[0].podcast.id.rawValue)
    #expect(
      try await PodcastShowQuery().entities(for: [9_999, podcastID]).map(\.id) == [podcastID]
    )
    #expect(try await PodcastShowQuery().entities(matching: "first").isEmpty)
    #expect(try await PodcastEpisodeQuery().entities(matching: "first").map(\.id) == [ids[0]])
  }

  // MARK: - Playing

  @Test("a named episode starts from a cold launch")
  func coldEpisode() async throws {
    let episodes = try await seed([Create.unsavedEpisode(title: "A named episode")])
    try await play("a named episode")
    #expect(sharedState.currentEpisodeID == episodes[0].id)
    #expect(sharedState.playbackStatus.playing)
    #expect(await Container.shared.playManager().settledOnDeckID == episodes[0].id)
  }

  @Test("a podcast plays its newest unfinished episode")
  func podcastNewest() async throws {
    let episodes = try await seed([
      Create.unsavedEpisode(title: "Older", pubDate: Date(timeIntervalSince1970: 1)),
      Create.unsavedEpisode(title: "Newer", pubDate: Date(timeIntervalSince1970: 2)),
      Create.unsavedEpisode(
        title: "Finished",
        pubDate: Date(timeIntervalSince1970: 3),
        finishDate: Date()
      ),
    ])
    try await play("a saved show")
    #expect(sharedState.currentEpisodeID == episodes.first { $0.title == "Newer" }?.id)
  }

  @Test("a podcast resumes its current unfinished episode over a newer one")
  func podcastResume() async throws {
    let episodes = try await seed([
      Create.unsavedEpisode(title: "Older", pubDate: Date(timeIntervalSince1970: 1)),
      Create.unsavedEpisode(title: "Newer", pubDate: Date(timeIntervalSince1970: 2)),
    ])
    let older = try #require(episodes.first { $0.title == "Older" })
    await Container.shared.appLauncher().prepareForPlayback()
    try await Container.shared.playManager().load(older)
    try await play("a saved show")
    #expect(sharedState.currentEpisodeID == older.id)
  }

  @Test("what can't play says why")
  func failures() async throws {
    let episodes = try await seed([Create.unsavedEpisode(title: "Finished", finishDate: Date())])
    let library = Container.shared.siriLibrary()
    let podcast = PlayableAudio.podcast(
      PodcastShowEntity(try #require(try await library.podcasts([episodes[0].podcast.id]).first))
    )
    await #expect(throws: PlayAudioFailure.noUnplayedEpisode) { try await play(podcast) }
    await #expect(throws: PlayAudioFailure.noUnplayedEpisode) {
      try await play(podcast, at: .next)
    }
    await #expect(throws: PlayAudioFailure.unsupported) {
      try await play("Finished", attributes: [.shuffle])
    }
    try await Container.shared.podcastDeleter().delete(episodes[0].podcast.id)
    await #expect(throws: PlayAudioFailure.missing) { try await play(podcast) }
    await #expect(throws: PlayAudioFailure.missing) { try await play(podcast, at: .tail) }
    #expect(sharedState.currentEpisodeID == nil)
  }

  // MARK: - Up Next

  @Test("play next and play last add to Up Next without interrupting")
  func queueLocations() async throws {
    let episodes = try await seed([
      Create.unsavedEpisode(title: "Playing"), Create.unsavedEpisode(title: "Queued"),
      Create.unsavedEpisode(title: "Sooner"), Create.unsavedEpisode(title: "Later"),
    ])
    func id(_ title: String) -> Episode.ID? { episodes.first { $0.title == title }?.id }
    try await play("playing")
    try await Container.shared.queue().append(try #require(id("Queued")))
    try await play("sooner", at: .next)
    try await play("later", at: .tail)

    let queued = try await repo.podcastEpisodes(episodes.map(\.id))
      .filter { $0.queueOrder != nil }.sorted { ($0.queueOrder ?? 0) < ($1.queueOrder ?? 0) }
    #expect(queued.map(\.title) == ["Sooner", "Queued", "Later"])
    #expect(sharedState.currentEpisodeID == id("Playing"))
    #expect(sharedState.playbackStatus.playing)
  }

  @Test("queueing a podcast skips the episode already playing")
  func queuePodcast() async throws {
    let episodes = try await seed([
      Create.unsavedEpisode(title: "Older", pubDate: Date(timeIntervalSince1970: 1)),
      Create.unsavedEpisode(title: "Newer", pubDate: Date(timeIntervalSince1970: 2)),
    ])
    try await play("newer")
    try await play("a saved show", at: .next)
    let queued = try await repo.podcastEpisodes(episodes.map(\.id)).filter { $0.queueOrder != nil }
    #expect(queued.map(\.title) == ["Older"])
    #expect(sharedState.playbackStatus.playing)
  }

  // MARK: - While Loading

  // Until its audio session is ready, a load leaves the episode it replaces current.
  enum LoadPhase: CaseIterable {
    case recoveryLookup, audioSession, asset
  }

  private func seedThree() async throws -> (
    older: PodcastEpisode, middle: PodcastEpisode, newest: PodcastEpisode
  ) {
    let episodes = try await seed([
      Create.unsavedEpisode(title: "Older", pubDate: Date(timeIntervalSince1970: 1)),
      Create.unsavedEpisode(title: "Middle", pubDate: Date(timeIntervalSince1970: 2)),
      Create.unsavedEpisode(title: "Newest", pubDate: Date(timeIntervalSince1970: 3)),
    ])
    return (
      try #require(episodes.first { $0.title == "Older" }),
      try #require(episodes.first { $0.title == "Middle" }),
      try #require(episodes.first { $0.title == "Newest" })
    )
  }

  // Launches with one episode current, then starts playing another, which stops at the phase.
  // Starts only the player, since the cache manager also fetches the current episode.
  private func startLoading(
    _ selected: PodcastEpisode,
    replacing replaced: PodcastEpisode,
    until phase: LoadPhase,
    assetLoaded: AsyncLatch<Void>
  ) async throws -> Task<PlayManager.SelectionResult, any Error> {
    sharedState.currentEpisodeID = replaced.id
    if phase == .recoveryLookup {
      await assetLoader.respond(
        to: replaced.episode.mediaURL,
        error: TestError.assetLoadFailure(replaced)
      )
    }
    await playManager.start()
    #expect(sharedState.onDeck?.id == replaced.id)

    let assetLoading = AsyncLatch<Void>()
    switch phase {
    case .recoveryLookup: repo.podcastEpisodeFetchHold.holdNext()
    case .audioSession: PlayHelpers.failAudioSessionConfiguration()
    case .asset:
      await assetLoader.respond(to: selected.episode.mediaURL) { _ in
        assetLoading.open()
        try await assetLoaded.wait()
        return (true, .seconds(30))
      }
    }
    let selection = Task { try await playManager.play(selected) }
    switch phase {
    case .recoveryLookup: try await repo.podcastEpisodeFetchHold.awaitParked()
    case .audioSession: try await PlayHelpers.waitForFailedAudioSessionConfigurationAttempt()
    case .asset: try await assetLoading.wait()
    }
    #expect(sharedState.currentEpisodeID == (phase == .asset ? nil : replaced.id))
    return selection
  }

  @Test("a podcast plays its episode that is loading", arguments: LoadPhase.allCases)
  func podcastWhileLoading(phase: LoadPhase) async throws {
    let (older, middle, _) = try await seedThree()
    let assetLoaded = AsyncLatch<Void>()
    let selection = try await startLoading(
      middle,
      replacing: older,
      until: phase,
      assetLoaded: assetLoaded
    )
    Container.shared.fakeAudioSession().configurationErrors([])
    await assetLoader.respond(to: middle.episode.mediaURL, data: (true, .seconds(30)))

    try await play("a saved show")
    #expect(sharedState.currentEpisodeID == middle.id)
    #expect(sharedState.playbackStatus.playing)
    #expect(try await QueueHelpers.queuedEpisodeIDs == [older.id])

    repo.podcastEpisodeFetchHold.release()
    do {
      let result = try await selection.valueUnlessCancelled()
      #expect(result == .superseded)
    } catch is CancellationError {
      // The newer request ends the selection, which throws if it was still loading.
    }
    #expect(sharedState.currentEpisodeID == middle.id)
  }

  @Test(
    "queueing a podcast skips its episode that is loading",
    arguments: LoadPhase.allCases
  )
  func queuePodcastWhileLoading(phase: LoadPhase) async throws {
    let (older, middle, newest) = try await seedThree()
    let assetLoaded = AsyncLatch<Void>()
    let selection = try await startLoading(
      newest,
      replacing: older,
      until: phase,
      assetLoaded: assetLoaded
    )

    try await play("a saved show", at: .next)
    switch phase {
    case .recoveryLookup: repo.podcastEpisodeFetchHold.release()
    case .audioSession: try await PlayHelpers.recoverAudioSessionConfiguration()
    case .asset: assetLoaded.open()
    }
    #expect(try await selection.valueUnlessCancelled() == .ready)
    #expect(sharedState.currentEpisodeID == newest.id)
    #expect(try await Set(QueueHelpers.queuedEpisodeIDs) == [middle.id, older.id])
  }

  @Test("queueing a podcast skips the current episode while it is being finished")
  func queuePodcastWhileFinishing() async throws {
    let (_, middle, newest) = try await seedThree()
    try await play("newest")
    repo.markFinishedHold.holdNext()
    let finishing = Task { await playManager.finishEpisode() }
    try await repo.markFinishedHold.awaitParked()
    #expect(sharedState.currentEpisodeID == newest.id)

    try await play("a saved show", at: .next)
    repo.markFinishedHold.release()
    try await finishing.valueUnlessCancelled()
    #expect(sharedState.currentEpisodeID == middle.id)
    #expect(try await QueueHelpers.queuedEpisodeIDs.isEmpty)
  }

  // MARK: - Both Routes

  @Test(
    "a request arriving on both routes plays once, for the later one",
    arguments: [true, false]
  )
  func bothRoutes(appIntentsFirst: Bool) async throws {
    let episodes = try await seed([Create.unsavedEpisode(title: "Asked for twice")])
    await Container.shared.appLauncher().prepareForPlayback()
    let entity = PodcastEpisodeEntity(
      try #require(
        try await Container.shared.siriLibrary().episodes([episodes[0].id]).first
      )
    )
    let handler = try #require(
      AppDelegate().application(UIApplication.shared, handlerFor: INPlayMediaIntent())
        as? SiriMediaIntentHandler
    )
    func siriKit() async -> INPlayMediaIntentResponseCode {
      await withCheckedContinuation { continuation in
        handler.handle(intent: SiriTestIntent.named("Asked for twice")) {
          continuation.resume(returning: $0.code)
        }
      }
    }

    repo.podcastEpisodeFetchHold.holdNext()
    if appIntentsFirst {
      async let first: Void = play(.episode(entity))
      try await repo.podcastEpisodeFetchHold.awaitParked()
      #expect(await siriKit() == .success)
      // Siri has nothing to say about a request that another one replaced.
      try await first
    } else {
      async let first = siriKit()
      try await repo.podcastEpisodeFetchHold.awaitParked()
      try await play(.episode(entity))
      #expect(await first == .failure)
    }
    repo.podcastEpisodeFetchHold.release()
    #expect(sharedState.currentEpisodeID == episodes[0].id)
    #expect(sharedState.playbackStatus.playing)
    #expect(await responseCount(episodes[0]) == 1)
  }
}
