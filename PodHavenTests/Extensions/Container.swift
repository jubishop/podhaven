// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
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
    appHangTracking.context(.test) { FakeAppHangTracking() }.scope(.cached)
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
    carPlayNowPlaying.context(.test) { MainActor.assumeIsolated { FakeCarPlayNowPlaying() } }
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
    repo.context(.test) { [unowned self] in FakeRepo(self.makeRepo()) }.scope(.cached)
    recommendationRepo.context(.test) { [unowned self] in
      FakeRecommendationRepo(self.makeRecommendationRepo())
    }
    .scope(.cached)
    queue.context(.test) { [unowned self] in FakeQueue(self.makeQueue()) }.scope(.cached)
    observatory.context(.test) { [unowned self] in FakeObservatory(self.makeObservatory()) }
      .scope(.cached)

    // A request that no test configured fails the test instead of quietly succeeding.
    let unconfiguredRequest: FakeDataFetchable.DataHandler = { url in
      Issue.record("Request to unconfigured URL \(url)")
      throw TestError.unconfiguredRequest(url)
    }
    cacheManagerSession.context(.test) { FakeDataFetchable(defaultHandler: unconfiguredRequest) }
      .scope(.cached)
    iTunesServiceSession.context(.test) { FakeDataFetchable(defaultHandler: unconfiguredRequest) }
      .scope(.cached)
    podcastFeedSession.context(.test) { FakeDataFetchable(defaultHandler: unconfiguredRequest) }
      .scope(.cached)
    publisherTranscriptSession.context(.test) {
      FakeDataFetchable(defaultHandler: unconfiguredRequest)
    }
    .scope(.cached)

    notifications.context(.test) { [unowned self] in
      let notifier = self.notifier()
      return { name in notifier.stream(for: name) }
    }
    notificationObserver.context(.test) { [unowned self] in self.notifier() }.scope(.cached)

    mpRemoteCommandCenter.context(.test) { FakeMPRemoteCommandCenter() }.scope(.cached)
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

    sleeper.context(.test) { FakeSleeper() }.scope(.cached)

    continuousClockNow.context(.test) { [unowned self] in
      let clock = self.fakeContinuousClock()
      return { clock.now }
    }
    .scope(.cached)

    processCPUTime.context(.test) { { .seconds(0) } }.scope(.cached)

    isLowPowerModeEnabled.context(.test) { { false } }

    dateProvider.context(.test) { [unowned self] in self.fakeDate() }.scope(.cached)

    userNotificationCenter.context(.test) { FakeUserNotificationCenter() }.scope(.cached)

    fileManager.context(.test) { FakeFileManager() }.scope(.cached)
    databaseExportDirectory.context(.test) { TestFiles.uniqueURL() }.scope(.cached)
    // A test never writes to the real host Desktop, even when run in the Simulator.
    simulatorHostDesktop.context(.test) { TestFiles.uniqueURL() }.scope(.cached)
    // On My Mac the real one works across processes, and can log AppKit warnings as it closes.
    shareController.context(.test) { { _ in UIViewController() } }.scope(.cached)

    submitSentryFeedback.context(.test) { [unowned self] in
      self.fakeSentryFeedbackCapture().submit
    }
    .scope(.cached)

    controlCenter.context(.test) { FakeControlCenter() }.scope(.cached)

    widgetCenter.context(.test) { FakeWidgetCenter() }.scope(.cached)

    standardDefaults.context(.test) { FakeKeyValueStore() }.scope(.cached)
    sharedDefaults.context(.test) { FakeKeyValueStore() }.scope(.cached)

    // Same reasoning as `avPlayer` above: `uiApplication` is `@MainActor` in
    // production. Match its `#function` key directly to register the `.test`
    // override without touching the `@MainActor` accessor.
    _ = Factory<any ApplicationProviding>(self, key: "uiApplication") {
      Assert.fatal(
        "uiApplication default closure resolved in tests — .test override should always win"
      )
    }
    .context(.test) { FakeApplication() }
    .scope(.cached)

    bgTaskScheduler.context(.test) { FakeBGTaskScheduler() }.scope(.cached)

    networkPathMonitor.context(.test) { FakeNetworkPathMonitor() }.scope(.cached)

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
