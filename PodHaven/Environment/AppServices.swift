// Copyright Justin Bishop, 2027

import FactoryKit
import PodHavenData
import UIKit

extension Container {
  // Supplies what only the app can do for the package. Resolves nothing, so the app calls this
  // before any launch step can download or refresh a feed, or take a remote command.
  func registerAppServices() {
    isApplicationActive.register {
      { Container.shared.uiApplication().applicationState == .active }
    }
    notifyOfNewEpisodes.register {
      { podcast, episodes in
        await Container.shared.userNotificationManager()
          .scheduleNewEpisodeNotification(podcast: podcast, episodes: episodes)
      }
    }
    prepareForBackgroundRefresh.register {
      { await Container.shared.appLauncher().prepareForBackgroundRefresh() }
    }
    prepareForPlayback.register {
      { await Container.shared.appLauncher().prepareForPlayback() }
    }
    startBackgroundTask.register {
      { name, onExpiration in BackgroundTask.start(withName: name, onExpiration: onExpiration) }
    }
  }
}
