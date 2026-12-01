// Copyright Justin Bishop, 2025

import AVFoundation
import FactoryKit
import Foundation
import MediaPlayer
import Semaphore
import Testing

@testable import PodHaven

@MainActor
enum PlayHelpers {
  // MARK: - Dependency Access

  private static var audioSession: FakeAudioSession { Container.shared.fakeAudioSession() }
  private static var dataLoader: FakeDataLoader { Container.shared.fakeDataLoader() }
  private static var episodeAssetLoader: FakeEpisodeAssetLoader {
    Container.shared.fakeEpisodeAssetLoader()
  }
  private static var playManager: PlayManager { Container.shared.playManager() }
  private static var queue: any Queueing { Container.shared.queue() }
  private static var repo: any Databasing { Container.shared.repo() }
  private static var sharedState: SharedState { Container.shared.sharedState() }
  private static var sleeper: FakeSleeper { Container.shared.sleeper() as! FakeSleeper }

  private static var avPlayer: FakeAVPlayer {
    Container.shared.avPlayer() as! FakeAVPlayer
  }

  // MARK: - Setup

  // Sets up command handling for tests (mirrors AppDelegate setup).
  static func setupCommandHandling() {
    CommandCenter.registerRemoteCommandHandlers()
    playManager.startStreamConsumers()
  }

  // MARK: - Action Helpers

  @discardableResult
  static func load(_ podcastEpisode: PodcastEpisode) async throws -> OnDeck {
    #expect(try await playManager.load(podcastEpisode))
    return try await Wait.forValue { @MainActor in sharedState.onDeck }
  }

  static func play() async throws {
    await playManager.play()
    try await waitFor(.playing)
  }

  static func pause() async throws {
    await playManager.pause()
    try await waitFor(.paused)
  }

  // Leaves the episode On Deck at currentTime, awaiting the reload Play starts.
  static func awaitOnDeckRecoveryReload(
    _ cause: OnDeckRecoveryState.Cause,
    duration: CMTime,
    currentTime: CMTime
  ) async throws -> PodcastEpisode {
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
      let loadedPlayer = avPlayer

      Container.shared.notifier()
        .continuation(for: AVAudioSession.mediaServicesWereResetNotification)
        .yield(Notification(name: AVAudioSession.mediaServicesWereResetNotification))

      try await Wait.until(
        { await avPlayer != loadedPlayer },
        { "Expected a new AVPlayer after the media services reset" }
      )
      try await Wait.until(
        { @MainActor in Container.shared.alert().config?.title == "Audio Services Restarted" },
        { @MainActor in "Expected an audio-services reset explanation" }
      )
    }

    try await waitForOnDeck(podcastEpisode)
    try await waitFor(.paused)
    try await waitFor(currentTime)
    #expect(avPlayer.seekRequests.isEmpty)
    await episodeAssetLoader.respond(to: mediaURL, data: (true, duration))
    return podcastEpisode
  }

  // MARK: - Interruption and Route Helpers

  static func beginAudioInterruption() async throws {
    let pauseCount = avPlayer.pauseCallCount
    Container.shared.notifier()
      .continuation(for: AVAudioSession.interruptionNotification)
      .yield(
        Notification(
          name: AVAudioSession.interruptionNotification,
          userInfo: [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue
          ]
        )
      )
    try await Wait.until(
      { @MainActor in avPlayer.pauseCallCount > pauseCount },
      { "Expected the interruption to pause playback" }
    )
  }

  static func endAudioInterruption(shouldResume: Bool) {
    let options: AVAudioSession.InterruptionOptions = shouldResume ? .shouldResume : []
    Container.shared.notifier()
      .continuation(for: AVAudioSession.interruptionNotification)
      .yield(
        Notification(
          name: AVAudioSession.interruptionNotification,
          userInfo: [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
            AVAudioSessionInterruptionOptionKey: options.rawValue,
          ]
        )
      )
  }

  // Loses the route of active playback, which AVPlayer answers by pausing. The
  // date stays pinned so the pause pairs with the loss within the route change
  // association window however slowly a loaded host delivers it.
  static func loseAudioRoute(playerPausesFirst: Bool = false) async throws {
    let fakeDate = Container.shared.fakeDate()
    fakeDate.freeze(at: fakeDate.now)
    try await waitFor(.playing)
    let revision = playManager.playbackRequestRevision
    if playerPausesFirst {
      avPlayer.pause()
      try await waitFor(.paused)
    }
    try await sendAudioRouteLoss()
    if !playerPausesFirst { avPlayer.pause() }
    try await Wait.until(
      { @MainActor in playManager.playbackRequestRevision != revision },
      { "Expected the route-loss pause to count as the latest playback request" }
    )
  }

  static func sendAudioRouteLoss() async throws {
    let routeChangeID = await playManager.latestAudioRouteChange?.id
    Container.shared.notifier()
      .continuation(for: AVAudioSession.routeChangeNotification)
      .yield(
        Notification(
          name: AVAudioSession.routeChangeNotification,
          userInfo: [
            AVAudioSessionRouteChangeReasonKey:
              AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
          ]
        )
      )
    try await Wait.until(
      { @MainActor in await playManager.latestAudioRouteChange?.id != routeChangeID },
      { "Expected the route change to be handled" }
    )
  }

  // MARK: - Audio Session Helpers

  static let audioSessionRetryDelays: [Duration] = [
    .milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2),
  ]

  static func failAudioSessionConfiguration(
    with error: any Error & Sendable = TestError.simulatedFailure
  ) {
    audioSession.configurationErrors(
      Array(repeating: error, count: audioSessionRetryDelays.count + 1)
    )
  }

  static func waitForFailedAudioSessionConfigurationAttempt() async throws {
    let session = audioSession
    let backoffCount = audioSessionRetryDelays.count
    try await Wait.until(
      { session.configurationErrors().count <= backoffCount },
      { "Expected a scripted audio-session configuration attempt to fail" }
    )
  }

  // Lets the configuration in backoff succeed on its next attempt.
  static func recoverAudioSessionConfiguration() async throws {
    let session = audioSession
    let failedAttempts = session.configureCallCount
    let backoffIndex = audioSessionRetryDelays.count - session.configurationErrors().count
    try #require(audioSessionRetryDelays.indices.contains(backoffIndex))
    session.configurationErrors([])
    try await advanceAudioSessionBackoff(audioSessionRetryDelays[backoffIndex]) {
      session.configureCallCount > failedAttempts
    }
  }

  // Advances backoff until every scripted configuration failure is consumed.
  static func advanceAudioSessionRetryBackoff() async throws {
    let session = audioSession
    for (index, delay) in audioSessionRetryDelays.enumerated() {
      let remainingErrors = audioSessionRetryDelays.count - index - 1
      try await advanceAudioSessionBackoff(delay) {
        session.configurationErrors().count <= remainingErrors
      }
    }
  }

  @discardableResult
  static func failingAudioSessionConfiguration<T: Sendable>(
    _ operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    failAudioSessionConfiguration()
    let task = Task { try await operation() }
    try await advanceAudioSessionRetryBackoff()
    return try await task.valueUnlessCancelled()
  }

  enum PreflightStop: CaseIterable { case configurationFailed, activationDeferred }

  // Runs an operation whose loads stop before their audio session is ready.
  @discardableResult
  static func stoppingInPreflight<T: Sendable>(
    _ stop: PreflightStop,
    _ operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    switch stop {
    case .configurationFailed:
      return try await failingAudioSessionConfiguration(operation)
    case .activationDeferred:
      deferAudioSessionActivation()
      defer { audioSession.activationError { $0 = nil } }
      return try await operation()
    }
  }

  enum Selection: CaseIterable { case play, load }
  enum OnDeckPlayback: CaseIterable { case playing, pausedBefore, pausedBetween }

  nonisolated static let overlappingSelections = OnDeckPlayback.allCases.flatMap { playback in
    Selection.allCases.flatMap { newer in PreflightStop.allCases.map { (playback, newer, $0) } }
  }

  // Plays `onDeck`, then has a newer play or load of `second` that stops in
  // preflight supersede a selection of `first` during its configuration backoff.
  static func overlapSelectionsStoppedInPreflight(
    onDeck: PodcastEpisode,
    first: PodcastEpisode,
    second: PodcastEpisode,
    newer: Selection,
    stop: PreflightStop,
    playback: OnDeckPlayback
  ) async throws {
    try await load(onDeck)
    try await play()
    if playback == .pausedBefore { try await pause() }
    let secondFailures = stop == .configurationFailed ? audioSessionRetryDelays.count + 1 : 0
    audioSession.configurationErrors(
      Array(repeating: TestError.simulatedFailure, count: 1 + secondFailures)
    )
    let firstSelection = Task { try await playManager.play(first) }
    try await sleeper.waitForSleepRequests(for: audioSessionRetryDelays[0])
    if playback == .pausedBetween { try await pause() }
    if stop == .activationDeferred { deferAudioSessionActivation() }
    defer { audioSession.activationError { $0 = nil } }

    let secondSelection = Task {
      switch newer {
      case .play: try await playManager.play(second) == .unavailable
      case .load: try await !playManager.load(second)
      }
    }
    #expect(try await firstSelection.valueUnlessCancelled() == .superseded)
    if stop == .configurationFailed { try await advanceAudioSessionRetryBackoff() }
    #expect(
      try await secondSelection.valueUnlessCancelled(),
      "Expected the newer \(newer) to stop in preflight"
    )
    #expect(await playManager.settledOnDeckID == onDeck.id)
  }

  private static func deferAudioSessionActivation() {
    audioSession.activationError {
      $0 = NSError(
        domain: NSOSStatusErrorDomain,
        code: AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue
      )
    }
  }

  // Other sleeps can share the backoff duration, so advance until the next
  // configuration attempt runs rather than once per matching sleep.
  private static func advanceAudioSessionBackoff(
    _ delay: Duration,
    until nextAttemptRan: @escaping @Sendable () -> Bool
  ) async throws {
    let sleeper = sleeper
    while !nextAttemptRan() {
      try await Wait.until(
        { nextAttemptRan() || sleeper.pendingDurations().contains(delay) },
        { "Expected audio-session configuration to back off for \(delay)" }
      )
      guard !nextAttemptRan() else { return }
      await sleeper.advanceTime(by: delay)
    }
  }

  // MARK: - Wait Helpers

  static func waitFor(_ status: PlaybackStatus) async throws {
    try await Wait.until(
      { Container.shared.sharedState().playbackStatus == status },
      {
        """
        Status is: \(Container.shared.sharedState().playbackStatus), \
        Expected: \(status)
        """
      }
    )
  }

  // Awaits the broadcast instead of a poll budget, so callers need a time limit.
  static func awaitStatus(_ status: PlaybackStatus) async throws {
    for await current in sharedState.$playbackStatus.stream() where current == status {
      return
    }
    throw TestError.waitUntilFailure(
      "Status is: \(sharedState.playbackStatus), Expected: \(status)"
    )
  }

  static func waitForPlayRate(_ rate: Float) async throws {
    try await Wait.until(
      { Container.shared.sharedState().playRate == rate },
      { "Expected playRate to be \(rate), got \(Container.shared.sharedState().playRate)" }
    )
  }

  static func waitFor(_ time: CMTime) async throws {
    try await Wait.until(
      { @MainActor in
        (sharedState.onDeck?.currentTime ?? .zero) == time
      },
      { @MainActor in
        """
        sharedState.onDeck?.currentTime: \(sharedState.onDeck?.currentTime ?? .zero), \
        Expected: \(time)
        """
      }
    )
  }

  static func waitForOnDeck(_ podcastEpisode: PodcastEpisode?) async throws {
    try await Wait.until(
      { @MainActor in sharedState.onDeck?.id == podcastEpisode?.id },
      { @MainActor in
        """
        OnDeck is: \(String(describing: sharedState.onDeck?.toString)), \
        Expected: \(String(describing: podcastEpisode?.toString))
        """
      }
    )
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

  static func waitForQueue(_ podcastEpisodes: [PodcastEpisode]) async throws {
    try await Wait.until(
      { try await queuedEpisodeIDs == podcastEpisodes.map(\.id) },
      {
        """
        Queue is: \(try await queuedEpisodeStrings), \
        Expected: \(await episodeStrings(podcastEpisodes))
        """
      }
    )
  }

  static func waitForQueueCount(_ expected: Int) async throws {
    try await Wait.until(
      { @MainActor in sharedState.queueCount == expected },
      { @MainActor in
        "Expected queueCount to be \(expected), but got \(sharedState.queueCount)"
      }
    )
  }

  static func waitForCurrentItem<T: RawRepresentable & Sendable>(_ assetURL: T) async throws
  where T.RawValue == URL {
    try await Wait.until(
      { await currentAssetURL == assetURL.rawValue },
      {
        """
        Current url is: \(String(describing: await currentAssetURL?.absoluteString)), \
        Expected: \(String(describing: assetURL.rawValue.absoluteString))
        """
      }
    )
  }

  static func waitForNoCurrentItem() async throws {
    try await Wait.until(
      { await currentAssetURL == nil },
      { "Expected current asset url to be nil" }
    )
  }

  static func waitForPeriodicTimeObserver() async throws {
    try await Wait.until(
      { await hasPeriodicTimeObservation() },
      { "Expected periodic time observer to be set" }
    )
  }

  static func waitForLoadResponse<T: RawRepresentable & Sendable>(for assetURL: T, count: Int = 1)
    async throws where T.RawValue == URL
  {
    try await Wait.until(
      { await episodeAssetLoader.responseCount(for: assetURL) == count },
      {
        """
        responseCount for \(assetURL) is: \
        \(await episodeAssetLoader.responseCount(for: assetURL)), \
        expected: \(count)
        """
      }
    )
  }

  static func waitForAudioActive(_ active: Bool) async throws {
    try await Wait.until(
      { await audioSession.active == active },
      {
        "Expected active to be \(active), got \(await audioSession.active)"
      }
    )
  }

  static func waitForConfigureCallCount(callCount: Int) async throws {
    try await Wait.until(
      { await audioSession.configureCallCount == callCount },
      {
        """
        Expected callCount to be \(callCount), \
        but was \(await audioSession.configureCallCount)
        """
      }
    )
  }

  static func waitForConfigureCallCount(atLeast callCount: Int) async throws {
    try await Wait.until(
      { await audioSession.configureCallCount >= callCount },
      {
        """
        Expected callCount to be at least \(callCount), \
        but was \(await audioSession.configureCallCount)
        """
      }
    )
  }

  static func waitForEpisode<Value: Equatable & Sendable>(
    _ episodeID: Episode.ID,
    attribute keyPath: KeyPath<Episode, Value> & Sendable,
    toBe expectedValue: Value
  ) async throws {
    try await Wait.until(
      {
        guard let fetchedEpisode: Episode = try await repo.episode(episodeID)
        else { return false }

        return fetchedEpisode[keyPath: keyPath] == expectedValue
      },
      {
        let fetchedEpisode: Episode? = try await repo.episode(episodeID)
        let actualValue = fetchedEpisode.map { String(describing: $0[keyPath: keyPath]) } ?? "<nil>"
        return """
          Expected episode \(keyPath) to be \(expectedValue), \
          but got \(actualValue)
          """
      }
    )
  }

  static func waitForFinished(_ podcastEpisode: PodcastEpisode) async throws {
    try await Wait.until(
      {
        guard let fetchedEpisode: Episode = try await repo.episode(podcastEpisode.id)
        else { return false }

        return fetchedEpisode.finished
      },
      { "Expected \(podcastEpisode.toString) to become finished" }
    )
  }

  static func waitForNoNowPlayingInfo() async throws {
    try await Wait.until(
      { await !hasNowPlayingInfo },
      { "Expected nowPlayingInfo to be nil" }
    )
  }

  static func waitForNowPlayingInfo(key: String, value: (any Sendable)?) async throws {
    try await Wait.until(
      {
        await withNowPlayingInfo { info in
          guard let info else { return false }
          return valuesEqual(info[key], value)
        }
      },
      {
        let actualDescription = await withNowPlayingInfo { info in
          guard let info else { return "<no nowPlayingInfo>" }
          return String(describing: info[key])
        }
        let expectedDescription = String(describing: value)
        return "Expected \(key) to be \(expectedDescription) but got \(actualDescription)"
      }
    )
  }

  // MARK: - Timing Helpers

  static func executeMidLoad<T: RawRepresentable & Sendable>(
    for taggedURL: T,
    asyncProperties: (Bool, CMTime) = (true, .seconds(Double(60))),
    _ block: @escaping @Sendable () async throws -> Void
  ) async throws where T.RawValue == URL {
    let loadSemaphoreBegun = AsyncSemaphore(value: 0)
    let finishLoadingSemaphore = AsyncSemaphore(value: 0)
    await episodeAssetLoader.respond(to: taggedURL) { _ in
      loadSemaphoreBegun.signal()
      await finishLoadingSemaphore.wait()
      return asyncProperties
    }
    Task {
      do {
        try await loadSemaphoreBegun.waitUnlessCancelled()
        try await block()
      } catch {
        Issue.record(error)
      }
      finishLoadingSemaphore.signal()
    }
  }

  static func executeMidImageFetch(
    for imageURL: URL,
    uiImage: UIImage? = nil,
    _ block: @escaping @Sendable () async throws -> Void
  ) async throws {
    let uiImage = uiImage ?? FakeDataLoader.create(imageURL)
    let fetchSemaphoreBegun = AsyncSemaphore(value: 0)
    let finishFetchingSemaphore = AsyncSemaphore(value: 0)
    dataLoader.respond(to: imageURL) { _ in
      fetchSemaphoreBegun.signal()
      await finishFetchingSemaphore.wait()
      return uiImage.pngData()!
    }
    Task {
      do {
        try await fetchSemaphoreBegun.waitUnlessCancelled()
        try await block()
      } catch {
        Issue.record(error)
      }
      finishFetchingSemaphore.signal()
    }
  }

  static func executeMidSeek(
    finished: Bool = true,
    _ block: @escaping @Sendable () async throws -> Void
  ) async throws {
    let seekSemaphoreBegun = AsyncSemaphore(value: 0)
    let finishSeekingSemaphore = AsyncSemaphore(value: 0)
    avPlayer.seekHandler = { _ in
      seekSemaphoreBegun.signal()
      await finishSeekingSemaphore.wait()
      return finished
    }
    Task {
      do {
        try await seekSemaphoreBegun.waitUnlessCancelled()
        try await block()
      } catch {
        Issue.record(error)
      }
      finishSeekingSemaphore.signal()
    }
  }

  // MARK: - NowPlayingInfo Helpers

  @PlayActor
  static func withNowPlayingInfo<T: Sendable>(_ read: @Sendable ([String: Any]?) -> T) -> T {
    read(Container.shared.mpNowPlayingInfoCenter().nowPlayingInfo)
  }

  @PlayActor
  static var hasNowPlayingInfo: Bool {
    withNowPlayingInfo { $0 != nil }
  }

  @PlayActor
  static var nowPlayingPlaybackState: MPNowPlayingPlaybackState {
    Container.shared.mpNowPlayingInfoCenter().playbackState
  }

  @PlayActor
  static var nowPlayingCurrentTime: CMTime {
    withNowPlayingInfo { info in
      guard let info,
        let elapsed = info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double
      else { return .invalid }
      return CMTime.seconds(elapsed)
    }
  }

  @PlayActor
  static var nowPlayingHasArtwork: Bool {
    withNowPlayingInfo { info in
      guard let info else { return false }
      return info[MPMediaItemPropertyArtwork] != nil
    }
  }

  @PlayActor
  static var nowPlayingProgress: Double {
    withNowPlayingInfo { $0![MPNowPlayingInfoPropertyPlaybackProgress] as! Double }
  }

  // MARK: - Comparison Helpers

  static var currentAssetURL: URL? {
    guard let current = avPlayer.current as? FakeAVPlayerItem
    else { return nil }

    return current.url
  }

  static var queuedEpisodes: [PodcastEpisode] {
    get async throws {
      try await repo.db.read { db in
        try Episode
          .all()
          .queued()
          .order(\.queueOrder.asc)
          .including(required: Episode.podcast)
          .asRequest(of: PodcastEpisode.self)
          .fetchAll(db)
      }
    }
  }

  static var queuedEpisodeIDs: [Episode.ID] {
    get async throws {
      try await queuedEpisodes.map(\.id)
    }
  }

  static var queuedEpisodeStrings: [String] {
    get async throws {
      episodeStrings(try await queuedEpisodes)
    }
  }

  static func episodeStrings(_ podcastEpisodes: [PodcastEpisode]) -> [String] {
    podcastEpisodes.map(\.toString)
  }

  static func hasPeriodicTimeObservation() -> Bool {
    !(avPlayer.timeObservers.isEmpty)
  }
}
