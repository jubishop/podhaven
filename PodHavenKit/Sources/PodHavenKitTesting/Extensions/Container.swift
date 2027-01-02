// Copyright Justin Bishop, 2027

public import FactoryKit
import Foundation
public import PodHavenData
import PodHavenKit

extension Container {
  // Registers a fake for each system service and repository that PodHavenKit and PodHavenData
  // declare, and a database and a Siri catalog file of the test's own. A test target's
  // `autoRegister()` calls this first and then registers fakes for its own services. The container
  // stores these registrations, so they capture it unowned: a strong capture would keep each test's
  // container, and everything it caches, alive until the test process exits.
  public func registerKitFakes() {
    // Debug circular-dependency checks hold one process-wide lock across every resolution,
    // serializing concurrent tests behind each other's dependency construction.
    manager.circularDependencyTesting = false
    LogCapture.installOnce()

    continuousClockNow.context(.test) { [unowned self] in
      let clock = self.fakeContinuousClock()
      return { clock.now }
    }
    .scope(.cached)
    dateProvider.context(.test) { [unowned self] in self.fakeDate() }.scope(.cached)
    fileManager.context(.test) { [unowned self] in self.fakeFileManager() }.scope(.cached)
    standardDefaults.context(.test) { [unowned self] in self.fakeStandardDefaults() }.scope(.cached)
    sharedDefaults.context(.test) { [unowned self] in self.fakeSharedDefaults() }.scope(.cached)

    appDB.context(.test) { TestDatabase.make() }.scope(.cached)
    siriCatalogFile.context(.test) {
      SiriCatalogFile(
        url: TestFiles.uniqueURL().appendingPathComponent(SiriAppGroupFile.catalog.rawValue)
      )
    }
    .scope(.cached)

    databaseExportDirectory.context(.test) { TestFiles.uniqueURL() }.scope(.cached)
    // A test never writes to the real host Desktop, even when run in the Simulator.
    simulatorHostDesktop.context(.test) { TestFiles.uniqueURL() }.scope(.cached)

    repo.context(.test) { [unowned self] in self.fakeRepo() }.scope(.cached)
    queue.context(.test) { [unowned self] in self.fakeQueue() }.scope(.cached)
    observatory.context(.test) { [unowned self] in self.fakeObservatory() }.scope(.cached)
    recommendationRepo.context(.test) { [unowned self] in self.fakeRecommendationRepo() }
      .scope(.cached)
    nlContextualEmbedding.context(.test) { FakeEmbeddable() }.scope(.cached)
    audioFileProvider.context(.test) { [unowned self] in self.fakeAudioFileProvider() }
      .scope(.cached)
    audioFileHasher.context(.test) { FakeAudioFileHasher() }.scope(.cached)
    bgTaskScheduler.context(.test) { [unowned self] in self.fakeBGTaskScheduler() }.scope(.cached)

    cacheManagerSession.context(.test) { [unowned self] in self.fakeCacheManagerSession() }
      .scope(.cached)
    loadDownloadedAudio.context(.test) { [unowned self] in self.fakeDownloadedAudioLoader().load }
    iTunesServiceSession.context(.test) { [unowned self] in self.fakeITunesServiceSession() }
      .scope(.cached)
    podcastFeedSession.context(.test) { [unowned self] in self.fakePodcastFeedSession() }
      .scope(.cached)
    publisherTranscriptSession.context(.test) { [unowned self] in
      self.fakePublisherTranscriptSession()
    }
    .scope(.cached)
    networkPathMonitor.context(.test) { [unowned self] in self.fakeNetworkPathMonitor() }
      .scope(.cached)
    notifications.context(.test) { [unowned self] in
      let notifier = self.notifier()
      return { name in notifier.stream(for: name) }
    }
    notificationObserver.context(.test) { [unowned self] in self.notifier() }.scope(.cached)
    mpRemoteCommandCenter.context(.test) { [unowned self] in self.fakeMPRemoteCommandCenter() }
      .scope(.cached)
    mpNowPlayingInfoCenter.context(.test) { FakeMPNowPlayingInfoCenter() }.scope(.cached)
    // `avPlayer` is `@MainActor` in the production extension, so reading it
    // requires Main isolation. `autoRegister()` is a non-isolated protocol
    // requirement and runs on whichever actor first resolves any factory in
    // this container — under Swift Testing that's the cooperative pool, where
    // `MainActor.assumeIsolated` traps. Construct the registration directly
    // with the matching key (the production accessor uses `key: #function` =
    // `"avPlayer"`) so we don't touch the `@MainActor` accessor here. The
    // default closure is unreachable because xctest auto-activates `.test`.
    _ = Factory<any AVPlayable>(self, key: "avPlayer") {
      Assert.fatal("avPlayer default closure resolved in tests — .test override should always win")
    }
    .context(.test) {
      MainActor.assumeIsolated { FakeAVPlayer() }
    }
    .scope(.cached)
    audioSession.context(.test) { [unowned self] in self.fakeAudioSession() }
    loadEpisodeAsset.context(.test) { [unowned self] in
      self.fakeEpisodeAssetLoader().loadEpisodeAsset
    }
    processCPUTime.context(.test) { { .seconds(0) } }.scope(.cached)
    sleeper.context(.test) { [unowned self] in self.fakeSleeper() }.scope(.cached)
    isLowPowerModeEnabled.context(.test) { { false } }
    // nil = inherit from parent, avoiding priority-based starvation in tests.
    taskPriority.context(.test) { { _ in nil } }
    userNotificationCenter.context(.test) { [unowned self] in self.fakeUserNotificationCenter() }
      .scope(.cached)

    // Production's scope governs, so tests see whether the logger is read again after start.
    sentryLogger.context(.test) { [unowned self] in self.fakeSentrySDK().logger }
    appHangTracking.context(.test) { [unowned self] in self.fakeAppHangTracking() }.scope(.cached)
    siriDiagnosticCapture.context(.test) { { _ in } }
    metricKitCrashCapture.context(.test) { { _, _ in } }
    metricKitExitCapture.context(.test) { { _ in } }
    metricKitReports.context(.test) { FakeMetricKitReports() }.scope(.cached)
    opmlDiagnosticCapture.context(.test) { { _, _ in } }
    submitSentryFeedback.context(.test) { [unowned self] in
      self.fakeSentryFeedbackCapture().submit
    }
    .scope(.cached)
  }

  // Swaps the on-device model for `embeddable`, and the contextual embedding for one built around it.
  @discardableResult
  public func useEmbeddable(_ embeddable: some Embeddable) -> ContextualEmbedding {
    nlContextualEmbedding.context(.test) { embeddable }
    nlContextualEmbedding.reset(.scope)
    contextualEmbedding.reset(.scope)
    return contextualEmbedding()
  }
}
