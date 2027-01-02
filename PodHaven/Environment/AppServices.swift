// Copyright Justin Bishop, 2027

import FactoryKit
import Nuke
import PodHavenData
import UIKit

extension Container {
  // Supplies what only the app can do for the package. Resolves nothing, so the app calls this
  // before any launch step can download or refresh a feed, or take a remote command.
  func registerAppServices() {
    applicationStateName.register {
      { Container.shared.uiApplication().applicationState.name }
    }
    endEditing.register {
      { Container.shared.uiApplication().endEditing() }
    }
    isApplicationActive.register {
      { Container.shared.uiApplication().applicationState == .active }
    }
    loadArtwork.register {
      { url in try await Container.shared.imagePipeline().image(for: url) }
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
    requestNotificationAuthorization.register {
      { await Container.shared.userNotificationManager().requestAuthorizationIfNeeded() }
    }
    startBackgroundTask.register {
      { name, onExpiration in BackgroundTask.start(withName: name, onExpiration: onExpiration) }
    }
  }
}
