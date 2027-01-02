// Copyright Justin Bishop, 2027

public import FactoryKit
import PodHavenKit

#if canImport(UIKit)
public import Foundation
public import UIKit
#endif

public typealias NotifyOfNewEpisodes =
  @Sendable (_ podcast: Podcast, _ episodes: [Episode]) async -> Void

// What the package asks of the app, besides a background task. The app registers each as it starts,
// before it can refresh a feed or take a remote command.
extension Container {
  // For logs, which tell apart more states than `isApplicationActive` does.
  public var applicationStateName: Factory<@MainActor @Sendable () -> String> {
    Factory(self) { Assert.fatal("The app has registered no way to name its state") }
  }

  // Hides the keyboard by taking focus from the text field that has it, if any.
  public var endEditing: Factory<@MainActor @Sendable () -> Void> {
    Factory(self) { Assert.fatal("The app has registered no way to end text editing") }
  }

  public var isApplicationActive: Factory<@MainActor @Sendable () -> Bool> {
    Factory(self) { Assert.fatal("The app has registered no way to read its state") }
  }

  #if canImport(UIKit)
  public var loadArtwork: Factory<@Sendable (URL) async throws -> UIImage> {
    Factory(self) { Assert.fatal("The app has registered no way to load artwork") }
  }
  #endif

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

  // Asks for permission to notify, unless the user has already answered.
  public var requestNotificationAuthorization: Factory<@Sendable () async -> Void> {
    Factory(self) { Assert.fatal("The app has registered no way to ask to notify") }
  }
}
