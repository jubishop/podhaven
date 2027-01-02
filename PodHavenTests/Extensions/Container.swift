// Copyright Justin Bishop, 2025

public import FactoryKit
import Foundation
import Intents
import Nuke
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing
import UIKit

@testable import PodHaven

extension Container: @retroactive AutoRegistering {
  public func autoRegister() {
    // The container stores these registrations, so they capture it unowned: a strong capture
    // would keep each test's container, and everything it caches, alive until the test process
    // exits. A closure a registration returns can outlive the container, so it captures the
    // fakes it needs instead.

    registerKitFakes()
    registerAppServices()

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

    loadEpisodeAsset.context(.test) { [unowned self] in
      self.fakeEpisodeAssetLoader().loadEpisodeAsset
    }

    isLowPowerModeEnabled.context(.test) { { false } }

    userNotificationCenter.context(.test) { [unowned self] in self.fakeUserNotificationCenter() }
      .scope(.cached)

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

    // `uiApplication` is `@MainActor` in production, so like `avPlayer` in
    // `registerKitFakes()`, match its `#function` key directly to register the
    // `.test` override without touching the `@MainActor` accessor.
    _ = Factory<any ApplicationProviding>(self, key: "uiApplication") {
      Assert.fatal(
        "uiApplication default closure resolved in tests — .test override should always win"
      )
    }
    .context(.test) { [unowned self] in self.fakeApplication() }
    .scope(.cached)

    // Nuke's default memory cache is process-wide and would serve images across tests.
    imagePipeline.context(.test) { [unowned self] in
      var configuration = ImagePipeline.Configuration(dataLoader: self.fakeDataLoader())
      configuration.imageCache = ImageCache()
      return ImagePipeline(configuration: configuration)
    }
    .scope(.cached)
  }
}
