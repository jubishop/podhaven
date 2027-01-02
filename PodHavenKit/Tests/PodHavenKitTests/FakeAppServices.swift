// Copyright Justin Bishop, 2027

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting

extension Container {
  var fakeAppServices: Factory<FakeAppServices> {
    Factory(self) { FakeAppServices() }.scope(.cached)
  }
}

// Stands in for what the app does for a feed refresh, besides start its background tasks, for the
// sheets it opens, and for what it tells of its state.
final class FakeAppServices: Sendable {
  let applicationStateName = ThreadSafe("active")
  let hasCarPlayScene = ThreadSafe(false)
  let isApplicationActive = ThreadSafe(true)
  let isProtectedDataAvailable = ThreadSafe(true)
  let openedEpisodeDetails = ThreadSafe<[Episode.ID]>([])
  let openedOPMLImports = ThreadSafe<[OPMLFile.ID]>([])
  let openedPlayBarSheets = ThreadSafe(0)

  func prepareForBackgroundRefresh() {
    Container.shared.stateManager().start()
    Container.shared.cacheManager().start()
  }
}
