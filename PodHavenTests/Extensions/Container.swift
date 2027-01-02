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

    // The real one works across processes.
    shareController.context(.test) { { _ in UIViewController() } }.scope(.cached)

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
