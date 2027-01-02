// Copyright Justin Bishop, 2027

public import FactoryKit
import PodHavenKit

public typealias NotifyOfNewEpisodes =
  @Sendable (_ podcast: Podcast, _ episodes: [Episode]) async -> Void

// What a feed refresh and the remote commands ask of the app, besides a background task. The app
// registers each as it starts, before it can refresh a feed or take a command.
extension Container {
  public var isApplicationActive: Factory<@MainActor @Sendable () -> Bool> {
    Factory(self) { Assert.fatal("The app has registered no way to read its state") }
  }

  public var notifyOfNewEpisodes: Factory<NotifyOfNewEpisodes> {
    Factory(self) { Assert.fatal("The app has registered no way to notify of new episodes") }
  }

  // Starts what a refresh needs in a launch that never reaches the foreground.
  public var prepareForBackgroundRefresh: Factory<@Sendable () async -> Void> {
    Factory(self) { Assert.fatal("The app has registered no way to prepare for a refresh") }
  }

  // Starts what playback needs in a launch that never reaches the foreground.
  public var prepareForPlayback: Factory<@Sendable () async -> Void> {
    Factory(self) { Assert.fatal("The app has registered no way to prepare for playback") }
  }
}
