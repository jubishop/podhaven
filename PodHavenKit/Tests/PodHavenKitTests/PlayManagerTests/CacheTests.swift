// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Tagged
import Testing

@Suite("of Cache functionality tests", .container)
@MainActor struct CacheTests {
  enum TransientCacheFailure: CaseIterable {
    case fileProtection, mediaServicesReset, unclassified

    var error: any Error {
      switch self {
      case .fileProtection: CocoaError(.fileReadNoPermission)
      case .mediaServicesReset:
        NSError(domain: AVFoundationErrorDomain, code: AVError.mediaServicesWereResetCode)
      case .unclassified: TestError.simulatedFailure
      }
    }
  }

  enum BadCacheContent: CaseIterable {
    case unrecognizedFormat, unparseableFile, decodeFailure, missingFile, wrappedDecodeFailure,
      notPlayable

    var response: FakeEpisodeAssetLoader.LoadHandler {
      switch self {
      case .unrecognizedFormat: { _ in throw AVError(.fileFormatNotRecognized) }
      case .unparseableFile: { _ in throw AVError(.fileFailedToParse) }
      case .decodeFailure: { _ in throw AVError(.decodeFailed) }
      case .missingFile: { _ in throw URLError(.fileDoesNotExist) }
      case .wrappedDecodeFailure:
        { _ in
          throw AVError(.unknown, userInfo: [NSUnderlyingErrorKey: AVError(.undecodableMediaData)])
        }
      case .notPlayable: { _ in (false, .seconds(30)) }
      }
    }
  }

  @DynamicInjected(\.cacheManager) private var cacheManager
  @DynamicInjected(\.fakeEpisodeAssetLoader) private var episodeAssetLoader
  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.queue) private var queue
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.stateManager) private var stateManager

  private var avPlayer: FakeAVPlayer {
    Container.shared.fakeAVPlayer()
  }
  private var fileManager: FakeFileManager {
    Container.shared.fakeFileManager()
  }

  init() async throws {
    stateManager.start()
    cacheManager.start()
    PlayHelpers.setupCommandHandling()
  }

  // MARK: - Cache Functionality

  @Test("loading episode with cached media uses cached URL")
  func loadingEpisodeWithCachedMediaUsesCachedURL() async throws {
    await playManager.start()
    let cachedFilename = "cached-episode.mp3"
    let podcastEpisode = try await Create.podcastEpisode(
      Create.unsavedEpisode(cachedFilename: cachedFilename)
    )

    try await playManager.load(podcastEpisode)
    let cachedURL = try #require(podcastEpisode.episode.cachedURL)
    try await PlayHelpers.waitForCurrentItem(cachedURL)

    // Verify the asset was loaded with the resolved cached URL
    let currentItem = try #require(avPlayer.current as? FakeAVPlayerItem)
    #expect(currentItem.url == cachedURL.rawValue)
  }

  @Test("loading episode without cached media uses original URL")
  func loadingEpisodeWithoutCachedMediaUsesOriginalURL() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    try await playManager.load(podcastEpisode)
    try await PlayHelpers.waitForCurrentItem(podcastEpisode.episode.mediaURL)

    // Verify the asset was loaded with the original media URL
    let currentItem = try #require(avPlayer.current as? FakeAVPlayerItem)
    #expect(currentItem.url == podcastEpisode.episode.mediaURL.rawValue)
  }

  @Test("loading episode falls back to original URL if cached media URL fails")
  func loadingEpisodeFallsBackToOriginalURLIfCachedMediaURLFails() async throws {
    await playManager.start()
    let cachedFilename = "cached-episode.mp3"
    let podcastEpisode = try await Create.podcastEpisode(
      Create.unsavedEpisode(cachedFilename: cachedFilename)
    )

    await episodeAssetLoader.respond(
      to: try #require(podcastEpisode.episode.cachedURL),
      error: TestError.assetLoadFailure(podcastEpisode)
    )

    try await playManager.load(podcastEpisode)
    try await PlayHelpers.waitForCurrentItem(podcastEpisode.episode.mediaURL)

    // Verify the asset was loaded with the original media URL
    let currentItem = try #require(avPlayer.current as? FakeAVPlayerItem)
    #expect(currentItem.url == podcastEpisode.episode.mediaURL.rawValue)
  }

  @Test(
    "transient cached asset failure streams without discarding the cache",
    arguments: TransientCacheFailure.allCases
  )
  func transientCachedAssetFailureKeepsCache(failure: TransientCacheFailure) async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode(
      Create.unsavedEpisode(cachedFilename: "transient-cache-failure.mp3")
    )
    let cachedURL = try #require(podcastEpisode.episode.cachedURL)
    let cachedData = Data("intact download".utf8)
    try await fileManager.writeData(cachedData, to: cachedURL.rawValue)
    await episodeAssetLoader.respond(to: cachedURL, error: failure.error)

    try await playManager.load(podcastEpisode)
    try await PlayHelpers.waitForCurrentItem(podcastEpisode.episode.mediaURL)

    let storedEpisode = try #require(try await repo.episode(podcastEpisode.id))
    #expect(storedEpisode.cachedURL == cachedURL)
    #expect(!storedEpisode.downloading)
    #expect(try await fileManager.readData(from: cachedURL.rawValue) == cachedData)
  }

  @Test(
    "bad cached content is discarded, streamed, and downloaded again",
    arguments: BadCacheContent.allCases
  )
  func badCachedContentIsDiscarded(content: BadCacheContent) async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode(
      Create.unsavedEpisode(cachedFilename: "bad-cache-content.mp3")
    )
    let cachedURL = try #require(podcastEpisode.episode.cachedURL)
    try await fileManager.writeData(Data("bad download".utf8), to: cachedURL.rawValue)
    await episodeAssetLoader.respond(to: cachedURL, content.response)

    try await playManager.load(podcastEpisode)
    try await PlayHelpers.waitForCurrentItem(podcastEpisode.episode.mediaURL)
    _ = try await CacheHelpers.waitForDownloadTask(podcastEpisode.id)

    #expect(try await repo.episode(podcastEpisode.id)?.cachedURL == nil)
    #expect(!fileManager.fileExists(at: cachedURL.rawValue))
  }

  @Test("loading an unreadable shared cache replaces the physical file")
  func loadingUnreadableSharedCacheReplacesPhysicalFile() async throws {
    await playManager.start()
    let mediaURL = MediaURL(
      try #require(URL(string: "https://example.com/shared-cache-repair.mp3"))
    )
    let cachedFilename = "\(mediaURL.rawValue.hash(to: 12)).mp3"
    let unsavedEpisode = try Create.unsavedEpisode(
      mediaURL: mediaURL,
      cachedFilename: cachedFilename
    )
    let (target, survivor) = try await Create.twoPodcastEpisodes(
      unsavedEpisode,
      unsavedEpisode
    )
    let cachedURL = try #require(target.episode.cachedURL)
    let unreadableData = Data("unreadable shared cache".utf8)
    let replacementData = Data("valid replacement download".utf8)
    try await fileManager.writeData(unreadableData, to: cachedURL.rawValue)
    await episodeAssetLoader.respond(
      to: cachedURL,
      error: AVError(.fileFormatNotRecognized)
    )

    try await playManager.load(target)
    try await PlayHelpers.waitForCurrentItem(target.episode.mediaURL)
    let taskID = try await CacheHelpers.waitForDownloadTask(target.id)
    try await CacheHelpers.simulateBackgroundFinish(taskID, data: replacementData)
    try await CacheHelpers.waitForNotDownloading(target.id)

    #expect(try await repo.episode(target.id)?.cachedURL == cachedURL)
    #expect(try await repo.episode(survivor.id)?.cachedURL == cachedURL)
    #expect(try await fileManager.readData(from: cachedURL.rawValue) == replacementData)
  }

  @Test("cached asset cancellation preserves its cache")
  func cachedAssetCancellationPreservesItsCache() async throws {
    await playManager.start()
    let cachedFilename = "cached-cancelled-load.mp3"
    let cachedEpisode = try await Create.podcastEpisode(
      Create.unsavedEpisode(cachedFilename: cachedFilename)
    )
    let cachedURL = try #require(cachedEpisode.episode.cachedURL)
    await episodeAssetLoader.respond(to: cachedURL, error: CancellationError())

    await #expect(throws: CancellationError.self) {
      try await playManager.load(cachedEpisode)
    }

    let storedCachedEpisode = try #require(try await repo.episode(cachedEpisode.id))
    #expect(storedCachedEpisode.cachedURL == cachedURL)
    #expect(storedCachedEpisode.cacheStatus == .cached)
    #expect(!storedCachedEpisode.downloading)
  }

  @Test("episode cache is not cleared when loading")
  func episodeCacheIsNotClearedWhenLoading() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.unshiftToQueue(podcastEpisode.id)
    try await CacheHelpers.simulateBackgroundFinish(taskID)
    try await CacheHelpers.waitForCached(podcastEpisode.id)

    try await PlayHelpers.load(podcastEpisode)
    try await PlayHelpers.waitForQueue([])

    try await CacheHelpers.waitForCached(podcastEpisode.id)
  }

  // MARK: - Swap to Cached

  @Test("pausing swaps from remote URL to cached URL")
  func pausingSwapsFromRemoteURLToCachedURL() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    // Load and play from remote URL
    try await PlayHelpers.load(podcastEpisode)
    try await PlayHelpers.waitForCurrentItem(podcastEpisode.episode.mediaURL)
    try await PlayHelpers.play()

    // Simulate cache completion
    let taskID = try await CacheHelpers.waitForDownloadTask(podcastEpisode.id)
    try await CacheHelpers.simulateBackgroundFinish(taskID)
    let cachedURL = try await CacheHelpers.waitForCached(podcastEpisode.id)

    // Pause should trigger swap to cached
    try await PlayHelpers.pause()
    try await PlayHelpers.waitForCurrentItem(cachedURL)
  }

  @Test("seeking swaps from remote URL to cached URL")
  func seekingSwapsFromRemoteURLToCachedURL() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    // Load and play from remote URL
    try await PlayHelpers.load(podcastEpisode)
    try await PlayHelpers.waitForCurrentItem(podcastEpisode.episode.mediaURL)
    try await PlayHelpers.play()

    // Simulate cache completion
    let taskID = try await CacheHelpers.waitForDownloadTask(podcastEpisode.id)
    try await CacheHelpers.simulateBackgroundFinish(taskID)
    let cachedURL = try await CacheHelpers.waitForCached(podcastEpisode.id)

    // Seek should trigger swap to cached
    await playManager.seek(to: .seconds(30))
    try await PlayHelpers.waitForCurrentItem(cachedURL)
  }

  @Test("waiting to play swaps from remote URL to cached URL")
  func waitingToPlaySwapsFromRemoteURLToCachedURL() async throws {
    await playManager.start()
    let podcastEpisode = try await Create.podcastEpisode()

    // Load and play from remote URL
    try await PlayHelpers.load(podcastEpisode)
    try await PlayHelpers.waitForCurrentItem(podcastEpisode.episode.mediaURL)
    try await PlayHelpers.play()

    // Simulate cache completion
    let taskID = try await CacheHelpers.waitForDownloadTask(podcastEpisode.id)
    try await CacheHelpers.simulateBackgroundFinish(taskID)
    let cachedURL = try await CacheHelpers.waitForCached(podcastEpisode.id)

    // Waiting to play (buffering) should trigger swap to cached
    avPlayer.waitingToPlay()
    try await PlayHelpers.waitForCurrentItem(cachedURL)
  }

  // MARK: - On Deck

  @Test("episode set as onDeck gets cached")
  func episodeSetAsOnDeckGetsCached() async throws {
    let podcastEpisode = try await Create.podcastEpisode()

    try await PlayHelpers.load(podcastEpisode)

    try await CacheHelpers.waitForDownloading(podcastEpisode.id)
    let taskID = try await CacheHelpers.waitForDownloadTask(podcastEpisode.id)
    try await CacheHelpers.waitForResumed(taskID)

    let data = Data.random()
    let fileURL = try await CacheHelpers.simulateBackgroundFinish(taskID, data: data)
    try await CacheHelpers.waitForFileRemoved(fileURL)

    let cachedURL = try await CacheHelpers.waitForCached(podcastEpisode.id)
    try await CacheHelpers.waitForCachedFile(cachedURL)

    let actualData = try await CacheHelpers.cachedFileData(for: cachedURL)
    #expect(actualData == data)
  }

  @Test("dequeue while onDeck does not clear cache")
  func dequeueWhileOnDeckDoesNotClearCache() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.unshiftToQueue(podcastEpisode.id)
    try await CacheHelpers.simulateBackgroundFinish(taskID)
    try await CacheHelpers.waitForCached(podcastEpisode.id)

    try await PlayHelpers.load(podcastEpisode)
    try await queue.dequeue(podcastEpisode.id)
    try await PlayHelpers.waitForQueue([])

    try await CacheHelpers.waitForCached(podcastEpisode.id)
  }

  @Test("clearCache does nothing if episode is currentEpisodeID")
  func clearCacheDoesNothingIfEpisodeIsCurrentEpisodeID() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    let taskID = try await CacheHelpers.unshiftToQueue(podcastEpisode.id)
    try await CacheHelpers.simulateBackgroundFinish(taskID)
    try await CacheHelpers.waitForCached(podcastEpisode.id)

    try await PlayHelpers.load(podcastEpisode)

    #expect(try await cacheManager.clearCache(for: podcastEpisode.id) == nil)
    try await CacheHelpers.waitForCached(podcastEpisode.id)
  }

  @Test("changing onDeck to a different episode caches the new episode")
  func changingOnDeckToADifferentEpisodeCachesNewEpisode() async throws {
    let (podcastEpisode1, podcastEpisode2) = try await Create.twoPodcastEpisodes()

    try await PlayHelpers.load(podcastEpisode1)
    try await CacheHelpers.waitForDownloading(podcastEpisode1.id)
    let taskID1 = try await CacheHelpers.waitForDownloadTask(podcastEpisode1.id)
    try await CacheHelpers.waitForResumed(taskID1)

    try await PlayHelpers.load(podcastEpisode2)
    try await CacheHelpers.waitForDownloading(podcastEpisode2.id)
    let taskID2 = try await CacheHelpers.waitForDownloadTask(podcastEpisode2.id)
    try await CacheHelpers.waitForResumed(taskID2)

    #expect(taskID1 != taskID2)
  }
}
