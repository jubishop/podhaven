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

// Stands in for what the app does for a feed refresh, besides start its background tasks, for its
// request for permission to notify, and for the sheet it opens on an OPML file.
final class FakeAppServices: Sendable {
  let isApplicationActive = ThreadSafe(true)
  // Parks a request to notify before it is recorded.
  let notificationHold = CallHold()
  let notificationAuthorizationRequests = ThreadSafe(0)
  let openedOPMLImports = ThreadSafe<[OPMLFile.ID]>([])

  private let requests = ThreadSafe<[(podcast: Podcast, episodes: [Episode])]>([])

  var newEpisodes: [(podcast: Podcast, episodes: [Episode])] { requests() }
  var notifiedTitles: [[String]] { newEpisodes.map { $0.episodes.map(\.title) } }

  func notify(of episodes: [Episode], in podcast: Podcast) async {
    await notificationHold.park()
    requests { $0.append((podcast, episodes)) }
  }

  func prepareForBackgroundRefresh() {
    Container.shared.stateManager().start()
    Container.shared.cacheManager().start()
  }
}
