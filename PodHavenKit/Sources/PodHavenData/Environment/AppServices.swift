// Copyright Justin Bishop, 2027

public import FactoryKit
import PodHavenKit

#if canImport(UIKit)
public import Foundation
public import UIKit
#endif

public typealias OpenOPMLImportSheet =
  @MainActor @Sendable (_ viewModel: OPMLViewModel, _ opmlFile: OPMLFile) -> Void

// What the package asks of the app, besides a background task. The app registers each as it starts,
// before it can open its database, refresh a feed, or take a remote command.
extension Container {
  // Only an iOS app can ask the system how it was distributed.
  public var appDistributor: Factory<@concurrent () async throws -> AppDistribution> {
    Factory(self) { Assert.fatal("The app has registered no way to tell how it was distributed") }
  }

  // "active", "inactive", "background", or "unknown", for logs and diagnostics.
  public var applicationStateName: Factory<@MainActor @Sendable () -> String> {
    Factory(self) { Assert.fatal("The app has registered no way to name its state") }
  }

  // Hides the keyboard by taking focus from the text field that has it, if any.
  public var endEditing: Factory<@MainActor @Sendable () -> Void> {
    Factory(self) { Assert.fatal("The app has registered no way to end text editing") }
  }

  public var hasCarPlayScene: Factory<@MainActor @Sendable () -> Bool> {
    Factory(self) { Assert.fatal("The app has registered no way to find a CarPlay scene") }
  }

  public var isApplicationActive: Factory<@MainActor @Sendable () -> Bool> {
    Factory(self) { Assert.fatal("The app has registered no way to read its state") }
  }

  // Whether the phone is unlocked enough to read files that lock with it.
  public var isProtectedDataAvailable: Factory<@MainActor @Sendable () -> Bool> {
    Factory(self) { Assert.fatal("The app has registered no way to tell if the phone is locked") }
  }

  #if canImport(UIKit)
  public var loadArtwork: Factory<@Sendable (URL) async throws -> UIImage> {
    Factory(self) { Assert.fatal("The app has registered no way to load artwork") }
  }
  #endif

  public var openEpisodeDetailSheet: Factory<@MainActor @Sendable (PodcastEpisode) -> Void> {
    Factory(self) { Assert.fatal("The app has registered no way to open an episode's detail") }
  }

  // Shows the feeds of a file that has just been read, for the user to import or cancel.
  public var openOPMLImportSheet: Factory<OpenOPMLImportSheet> {
    Factory(self) { Assert.fatal("The app has registered no way to open an OPML import") }
  }

  public var openPlayBarSheet: Factory<@MainActor @Sendable (PlayBarViewModel) -> Void> {
    Factory(self) { Assert.fatal("The app has registered no way to open the play bar's sheet") }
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
