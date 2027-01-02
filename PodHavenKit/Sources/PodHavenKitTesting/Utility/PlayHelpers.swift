// Copyright Justin Bishop, 2025

public import AVFoundation
import FactoryKit
public import Foundation
import GRDB
public import MediaPlayer
public import PodHavenData
public import PodHavenKit
import Semaphore
import Testing

@MainActor
public enum PlayHelpers {
  // MARK: - Dependency Access

  private static var audioSession: FakeAudioSession { Container.shared.fakeAudioSession() }
  private static var episodeAssetLoader: FakeEpisodeAssetLoader {
    Container.shared.fakeEpisodeAssetLoader()
  }
  private static var playManager: PlayManager { Container.shared.playManager() }
  private static var queue: any Queueing { Container.shared.queue() }
  private static var repo: any Databasing { Container.shared.repo() }
  private static var sharedState: SharedState { Container.shared.sharedState() }
  private static var sleeper: FakeSleeper { Container.shared.fakeSleeper() }

  private static var avPlayer: FakeAVPlayer {
    Container.shared.fakeAVPlayer()
  }

  // MARK: - Setup

  // Sets up command handling for tests (mirrors AppDelegate setup).
  public static func setupCommandHandling() {
    CommandCenter.registerRemoteCommandHandlers()
    playManager.startStreamConsumers()
  }

  // MARK: - Action Helpers

  @discardableResult
  public static func load(_ podcastEpisode: PodcastEpisode) async throws -> OnDeck {
    #expect(try await playManager.load(podcastEpisode))
    return try await Wait.forValue { @MainActor in sharedState.onDeck }
  }

  public static func play() async throws {
    await playManager.play()
    try await waitFor(.playing)
  }

  public static func pause() async throws {
    await playManager.pause()
    try await waitFor(.paused)
  }

  // MARK: - Interruption and Route Helpers

  public static func beginAudioInterruption() async throws {
    let pauseCount = avPlayer.pauseCallCount
    deactivateAudioSession(source: .system)
    try await Wait.until(
      { @MainActor in avPlayer.pauseCallCount > pauseCount },
      { "Expected the interruption to pause playback" }
    )
  }

  public static func endAudioInterruption(shouldResume: Bool) {
    Container.shared.notifier()
      .post(
        AudioSession.resumptionRecommendationNotification,
        userInfo: [
          AudioSession.resumptionContextKey: FakeAudioResumptionContext(
            shouldResume: shouldResume
          )
        ]
      )
  }

  public static func deactivateAudioSession(source: AudioSession.DeactivationSource) {
    Container.shared.notifier()
      .post(
        AudioSession.didBecomeInactiveNotification,
        userInfo: [
          AudioSession.deactivationContextKey: FakeAudioDeactivationContext(source: source)
        ]
      )
  }

  // Loses the route of active playback, which AVPlayer answers by pausing. The
  // date stays pinned so the pause pairs with the loss within the route change
  // association window however slowly a loaded host delivers it.
  public static func loseAudioRoute(playerPausesFirst: Bool = false) async throws {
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

  public static func sendAudioRouteLoss() async throws {
    let routeChangeID = await playManager.latestAudioRouteChange?.id
    Container.shared.notifier()
      .continuation(for: AudioSession.routeChangeNotification)
      .yield(
        Notification(
          name: AudioSession.routeChangeNotification,
          userInfo: [
            AudioSession.routeChangeReasonKey:
              AudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
          ]
        )
      )
    try await Wait.until(
      { @MainActor in await playManager.latestAudioRouteChange?.id != routeChangeID },
      { "Expected the route change to be handled" }
    )
  }

  // MARK: - Audio Session Helpers

  public static let audioSessionRetryDelays: [Duration] = [
    .milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2),
  ]

  public static func failAudioSessionConfiguration(
    with error: any Error & Sendable = TestError.simulatedFailure
  ) {
    audioSession.configurationErrors(
      Array(repeating: error, count: audioSessionRetryDelays.count + 1)
    )
  }

  public static func waitForFailedAudioSessionConfigurationAttempt() async throws {
    let session = audioSession
    let backoffCount = audioSessionRetryDelays.count
    try await Wait.until(
      { session.configurationErrors().count <= backoffCount },
      { "Expected a scripted audio-session configuration attempt to fail" }
    )
  }

  // Lets the configuration in backoff succeed on its next attempt.
  public static func recoverAudioSessionConfiguration() async throws {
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
  public static func advanceAudioSessionRetryBackoff() async throws {
    let session = audioSession
    for (index, delay) in audioSessionRetryDelays.enumerated() {
      let remainingErrors = audioSessionRetryDelays.count - index - 1
      try await advanceAudioSessionBackoff(delay) {
        session.configurationErrors().count <= remainingErrors
      }
    }
  }

  @discardableResult
  public static func failingAudioSessionConfiguration<T: Sendable>(
    _ operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    failAudioSessionConfiguration()
    let task = Task { try await operation() }
    try await advanceAudioSessionRetryBackoff()
    return try await task.valueUnlessCancelled()
  }

  public enum PreflightStop: CaseIterable, Sendable { case configurationFailed, activationDeferred }

  // Runs an operation whose loads stop before their audio session is ready.
  @discardableResult
  public static func stoppingInPreflight<T: Sendable>(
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

  public enum Selection: CaseIterable, Sendable { case play, load }
  public enum OnDeckPlayback: CaseIterable, Sendable { case playing, pausedBefore, pausedBetween }

  public nonisolated static let overlappingSelections = OnDeckPlayback.allCases.flatMap {
    playback in
    Selection.allCases.flatMap { newer in PreflightStop.allCases.map { (playback, newer, $0) } }
  }

  // Plays `onDeck`, then has a newer play or load of `second` that stops in
  // preflight supersede a selection of `first` during its configuration backoff.
  public static func overlapSelectionsStoppedInPreflight(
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
        code: AudioSession.ErrorCode.cannotInterruptOthers.rawValue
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

  public static func waitFor(_ status: PlaybackStatus) async throws {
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
  public static func awaitStatus(_ status: PlaybackStatus) async throws {
    for await current in sharedState.$playbackStatus.stream() where current == status {
      return
    }
    throw WaitError.conditionUnmet(
      "Status is: \(sharedState.playbackStatus), Expected: \(status)"
    )
  }

  public static func waitForPlayRate(_ rate: Float) async throws {
    try await Wait.until(
      { Container.shared.sharedState().playRate == rate },
      { "Expected playRate to be \(rate), got \(Container.shared.sharedState().playRate)" }
    )
  }

  public static func waitFor(_ time: CMTime) async throws {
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

  public static func waitForOnDeck(_ podcastEpisode: PodcastEpisode?) async throws {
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

  public static func waitForQueue(_ podcastEpisodes: [PodcastEpisode]) async throws {
    try await Wait.until(
      { try await QueueHelpers.queuedEpisodeIDs == podcastEpisodes.map(\.id) },
      {
        """
        Queue is: \(try await queuedEpisodeStrings), \
        Expected: \(await episodeStrings(podcastEpisodes))
        """
      }
    )
  }

  public static func waitForCurrentItem<T: RawRepresentable & Sendable>(_ assetURL: T) async throws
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

  public static func waitForNoCurrentItem() async throws {
    try await Wait.until(
      { await currentAssetURL == nil },
      { "Expected current asset url to be nil" }
    )
  }

  public static func waitForPeriodicTimeObserver() async throws {
    try await Wait.until(
      { await hasPeriodicTimeObservation() },
      { "Expected periodic time observer to be set" }
    )
  }

  public static func waitForLoadResponse<T: RawRepresentable & Sendable>(
    for assetURL: T,
    count: Int = 1
  )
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

  public static func waitForAudioActive(_ active: Bool) async throws {
    try await Wait.until(
      { await audioSession.active == active },
      {
        "Expected active to be \(active), got \(await audioSession.active)"
      }
    )
  }

  public static func waitForConfigureCallCount(callCount: Int) async throws {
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

  public static func waitForConfigureCallCount(atLeast callCount: Int) async throws {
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

  public static func waitForEpisode<Value: Equatable & Sendable>(
    _ episodeID: Episode.ID,
    attribute keyPath: any KeyPath<Episode, Value> & Sendable,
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

  public static func waitForFinished(_ podcastEpisode: PodcastEpisode) async throws {
    try await Wait.until(
      {
        guard let fetchedEpisode: Episode = try await repo.episode(podcastEpisode.id)
        else { return false }

        return fetchedEpisode.finished
      },
      { "Expected \(podcastEpisode.toString) to become finished" }
    )
  }

  public static func waitForNoNowPlayingInfo() async throws {
    try await Wait.until(
      { await !hasNowPlayingInfo },
      { "Expected nowPlayingInfo to be nil" }
    )
  }

  public static func waitForNowPlayingInfo(key: String, value: (any Sendable)?) async throws {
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

  public static func executeMidLoad<T: RawRepresentable & Sendable>(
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

  // MARK: - NowPlayingInfo Helpers

  @PlayActor
  public static func withNowPlayingInfo<T: Sendable>(_ read: @Sendable ([String: Any]?) -> T) -> T {
    read(Container.shared.mpNowPlayingInfoCenter().nowPlayingInfo)
  }

  @PlayActor
  public static var hasNowPlayingInfo: Bool {
    withNowPlayingInfo { $0 != nil }
  }

  @PlayActor
  public static var nowPlayingPlaybackState: MPNowPlayingPlaybackState {
    Container.shared.mpNowPlayingInfoCenter().playbackState
  }

  @PlayActor
  public static var nowPlayingCurrentTime: CMTime {
    withNowPlayingInfo { info in
      guard let info,
        let elapsed = info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double
      else { return .invalid }
      return CMTime.seconds(elapsed)
    }
  }

  @PlayActor
  public static var nowPlayingProgress: Double? {
    withNowPlayingInfo { $0?[MPNowPlayingInfoPropertyPlaybackProgress] as? Double }
  }

  // MARK: - Comparison Helpers

  public static var currentAssetURL: URL? {
    guard let current = avPlayer.current as? FakeAVPlayerItem
    else { return nil }

    return current.url
  }

  public static var queuedEpisodeStrings: [String] {
    get async throws {
      episodeStrings(try await QueueHelpers.queuedEpisodes)
    }
  }

  public static func episodeStrings(_ podcastEpisodes: [PodcastEpisode]) -> [String] {
    podcastEpisodes.map(\.toString)
  }

  public static func hasPeriodicTimeObservation() -> Bool {
    !(avPlayer.timeObservers.isEmpty)
  }
}
