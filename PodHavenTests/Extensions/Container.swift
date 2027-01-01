// Copyright Justin Bishop, 2025

public import FactoryKit
import Foundation
import Intents
import Nuke
import Testing
import UIKit

@testable import PodHaven

extension Container: @retroactive AutoRegistering {
  public func autoRegister() {
    // The container stores these registrations, so they capture it unowned: a strong capture
    // would keep each test's container, and everything it caches, alive until the test process
    // exits. A closure a registration returns can outlive the container, so it captures the
    // fakes it needs instead.

    // Debug circular-dependency checks hold one process-wide lock across every resolution,
    // serializing concurrent tests behind each other's dependency construction.
    manager.circularDependencyTesting = false
    LogCapture.installOnce()
    // Production's scope governs, so tests see whether the logger is read again after start.
    sentryLogger.context(.test) { [unowned self] in self.fakeSentrySDK().logger }
    appHangTracking.context(.test) { [unowned self] in self.fakeAppHangTracking() }.scope(.cached)
    siriDiagnosticCapture.context(.test) { { _ in } }
    metricKitCrashCapture.context(.test) { { _, _ in } }
    metricKitExitCapture.context(.test) { { _ in } }
    metricKitReports.context(.test) { FakeMetricKitReports() }.scope(.cached)
    opmlDiagnosticCapture.context(.test) { { _, _ in } }
    exitProcess.context(.test) { { Issue.record("The app quit") } }
    siriAuthorizationStatus.context(.test) { { .authorized } }
    siriCatalogFile.context(.test) {
      SiriCatalogFile(
        url: TestFiles.uniqueURL().appendingPathComponent(SiriAppGroupFile.catalog.rawValue)
      )
    }
    .scope(.cached)
    carPlayNowPlaying.context(.test) { [unowned self] in self.fakeCarPlayNowPlaying() }
      .scope(.cached)
    carPlaySession.context(.test) {
      { delegate in
        let session = FakeCarPlaySession()
        session.delegate = delegate
        return session
      }
    }
    carPlayListLimits.context(.test) { { CarPlayListLimits(items: 100, sections: 10) } }

    appDB.context(.test) { TestDatabase.make() }.scope(.cached)
    repo.context(.test) { [unowned self] in self.fakeRepo() }.scope(.cached)
    recommendationRepo.context(.test) { [unowned self] in self.fakeRecommendationRepo() }
      .scope(.cached)
    queue.context(.test) { [unowned self] in self.fakeQueue() }.scope(.cached)
    observatory.context(.test) { [unowned self] in self.fakeObservatory() }
      .scope(.cached)

    cacheManagerSession.context(.test) { [unowned self] in self.fakeCacheManagerSession() }
      .scope(.cached)
    iTunesServiceSession.context(.test) { [unowned self] in self.fakeITunesServiceSession() }
      .scope(.cached)
    podcastFeedSession.context(.test) { [unowned self] in self.fakePodcastFeedSession() }
      .scope(.cached)
    publisherTranscriptSession.context(.test) { [unowned self] in
      self.fakePublisherTranscriptSession()
    }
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
    loadEpisodeAsset.context(.test) { [unowned self] in
      self.fakeEpisodeAssetLoader().loadEpisodeAsset
    }
    audioSession.context(.test) { [unowned self] in self.fakeAudioSession() }

    nlContextualEmbedding.context(.test) { FakeEmbeddable() }.scope(.cached)

    sleeper.context(.test) { [unowned self] in self.fakeSleeper() }.scope(.cached)

    continuousClockNow.context(.test) { [unowned self] in
      let clock = self.fakeContinuousClock()
      return { clock.now }
    }
    .scope(.cached)

    processCPUTime.context(.test) { { .seconds(0) } }.scope(.cached)

    isLowPowerModeEnabled.context(.test) { { false } }

    dateProvider.context(.test) { [unowned self] in self.fakeDate() }.scope(.cached)

    userNotificationCenter.context(.test) { [unowned self] in self.fakeUserNotificationCenter() }
      .scope(.cached)

    fileManager.context(.test) { [unowned self] in self.fakeFileManager() }.scope(.cached)
    databaseExportDirectory.context(.test) { TestFiles.uniqueURL() }.scope(.cached)
    // A test never writes to the real host Desktop, even when run in the Simulator.
    simulatorHostDesktop.context(.test) { TestFiles.uniqueURL() }.scope(.cached)
    // The real one works across processes.
    shareController.context(.test) { { _ in UIViewController() } }.scope(.cached)

    submitSentryFeedback.context(.test) { [unowned self] in
      self.fakeSentryFeedbackCapture().submit
    }
    .scope(.cached)

    controlCenter.context(.test) { [unowned self] in self.fakeControlCenter() }.scope(.cached)

    widgetCenter.context(.test) { [unowned self] in self.fakeWidgetCenter() }.scope(.cached)

    standardDefaults.context(.test) { [unowned self] in self.fakeStandardDefaults() }.scope(.cached)
    sharedDefaults.context(.test) { [unowned self] in self.fakeSharedDefaults() }.scope(.cached)

    // Same reasoning as `avPlayer` above: `uiApplication` is `@MainActor` in
    // production. Match its `#function` key directly to register the `.test`
    // override without touching the `@MainActor` accessor.
    _ = Factory<any ApplicationProviding>(self, key: "uiApplication") {
      Assert.fatal(
        "uiApplication default closure resolved in tests — .test override should always win"
      )
    }
    .context(.test) { [unowned self] in self.fakeApplication() }
    .scope(.cached)

    bgTaskScheduler.context(.test) { [unowned self] in self.fakeBGTaskScheduler() }.scope(.cached)

    networkPathMonitor.context(.test) { [unowned self] in self.fakeNetworkPathMonitor() }
      .scope(.cached)

    audioFileProvider.context(.test) { [unowned self] in self.fakeAudioFileProvider() }
      .scope(.cached)

    audioFileHasher.context(.test) { FakeAudioFileHasher() }.scope(.cached)

    // nil = inherit from parent, avoiding priority-based starvation in tests.
    taskPriority.context(.test) { { _ in nil } }

    // Nuke's default memory cache is process-wide and would serve images across tests.
    imagePipeline.context(.test) { [unowned self] in
      var configuration = ImagePipeline.Configuration(dataLoader: self.fakeDataLoader())
      configuration.imageCache = ImageCache()
      return ImagePipeline(configuration: configuration)
    }
    .scope(.cached)
  }

  // Swaps the on-device model for `embeddable`, and the contextual embedding for one built around it.
  @discardableResult
  func useEmbeddable(_ embeddable: some Embeddable) -> ContextualEmbedding {
    nlContextualEmbedding.context(.test) { embeddable }
    nlContextualEmbedding.reset(.scope)
    contextualEmbedding.reset(.scope)
    return contextualEmbedding()
  }
}
