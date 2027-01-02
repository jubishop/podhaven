// Copyright Justin Bishop, 2027

import FactoryKit
import Nuke
import PodHavenData
import PodHavenKitTesting
import Testing
import UIKit

@testable import PodHaven

// BackgroundTaskTests covers the app's answers on background tasks, and SheetAlertPresentationTests
// those on OPML imports.
@Suite("of what the app does for the package", .container)
@MainActor struct AppServicesTests {
  @Test(
    "the package sees the app as active only in the foreground with no interruption",
    arguments: [UIApplication.State.active, .inactive, .background]
  )
  func packageSeesApplicationState(state: UIApplication.State) {
    Container.shared.fakeApplication().applicationState = state

    #expect(Container.shared.isApplicationActive()() == (state == .active))
  }

  @Test(
    "playback's logs name the app's state",
    arguments: [
      (.active, "active"), (.inactive, "inactive"), (.background, "background"),
    ] as [(UIApplication.State, String)]
  )
  func playbackNamesApplicationState(state: UIApplication.State, name: String) {
    Container.shared.fakeApplication().applicationState = state

    #expect(Container.shared.applicationStateName()() == name)
  }

  @Test(
    "the package sees whether the phone is unlocked and CarPlay is connected",
    arguments: [(true, false), (false, true)]
  )
  func packageSeesProtectedDataAndCarPlay(unlocked: Bool, carPlay: Bool) {
    Container.shared.fakeApplication().isProtectedDataAvailable = unlocked
    Container.shared.fakeApplication().hasCarPlayScene = carPlay

    #expect(Container.shared.isProtectedDataAvailable()() == unlocked)
    #expect(Container.shared.hasCarPlayScene()() == carPlay)
  }

  @Test("the package loads artwork through the app's image pipeline")
  func packageLoadsArtworkThroughPipeline() async throws {
    let url = URL.valid("https://example.com/artwork.png")
    let data = try #require(FakeDataLoader.create(url).pngData())
    Container.shared.fakeDataLoader().respond(to: url, data: data)

    let artwork = try await Container.shared.loadArtwork()(url)

    let cached = Container.shared.imagePipeline().cache.cachedImage(for: ImageRequest(url: url))
    #expect(artwork.pngData() == cached?.image.pngData())
  }

  @Test("the package opens an episode's detail in a sheet")
  func packageOpensEpisodeDetailSheet() async throws {
    let podcastEpisode = try await Create.podcastEpisode()

    Container.shared.openEpisodeDetailSheet()(podcastEpisode)

    #expect(Container.shared.sheet().config?.userID == AnyHashable(podcastEpisode.id))
  }

  @Test("the package opens the play bar's sheet")
  func packageOpensPlayBarSheet() {
    let sheet = Container.shared.sheet()

    Container.shared.openPlayBarSheet()(PlayBarViewModel())
    // The sheet holds its view model, which holds the container.
    defer { sheet.dismiss() }

    #expect(sheet.config != nil)
    #expect(sheet.config?.userID == nil)
  }

  @Test("preparing for a background refresh starts the state and cache managers once")
  func preparationStartsManagersOnce() async {
    let prepare = Container.shared.prepareForBackgroundRefresh()

    let operations = await LogCapture.withSink { sink in
      await prepare()
      await prepare()
      return sink.captured()
        .filter { $0.metadata["operationState"] == "completed" }
        .compactMap { $0.metadata["operationKind"] }
    }

    #expect(operations == ["startup.stateManager", "startup.cacheManager"])
  }
}
