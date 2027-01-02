// Copyright Justin Bishop, 2027

import FactoryKit
import PodHavenData
import PodHavenKit
import PodHavenKitTesting

extension Container {
  var fakeEpisodeAudio: Factory<FakeEpisodeAudio> {
    Factory(self) { FakeEpisodeAudio() }.scope(.cached)
  }
}

// Stands in for the app's cache manager. The files it names don't exist, since the fake audio file
// provider and hasher open none.
final class FakeEpisodeAudio: Sendable {
  let hold = CallHold()
  let requestCount = ThreadSafe(0)

  func cachedURL(for episodeID: Episode.ID) async throws -> CachedURL? {
    requestCount { $0 += 1 }
    await hold.park(for: episodeID)
    return CachedURL(filename: "\(episodeID).mp3")
  }
}
