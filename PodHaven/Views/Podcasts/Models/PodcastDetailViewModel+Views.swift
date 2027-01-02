// Copyright Justin Bishop, 2027

import FactoryKit
import Logging
import PodHavenData
import PodHavenKit
import SwiftUI

// What builds the app's views, which the package can't see.
extension PodcastDetailViewModel {
  private static let log = Log.as(LogSubsystem.PodcastsView.detail)

  func showSettings() {
    guard let podcastID = podcast.podcastID, let settings else {
      Self.log.warning("Cannot show settings for unsaved podcast")
      return
    }
    let sheet = Container.shared.sheet()
    sheet(id: "podcast-settings-\(podcastID)") {
      PodcastSettingsView(viewModel: self, settings: settings)
    }
  }
}
