// Copyright Justin Bishop, 2027

import FactoryKit
import Nuke
import PodHavenData
import SwiftUI
import UIKit

extension Container {
  // Supplies what only the app can do for the package. Resolves nothing, so the app calls this
  // before any launch step or intent can open the database, download or refresh a feed, or take a
  // remote command.
  func registerAppServices() {
    appDistributor.register { AppDistribution.current }
    applicationStateName.register {
      { Container.shared.uiApplication().applicationState.name }
    }
    endEditing.register {
      { Container.shared.uiApplication().endEditing() }
    }
    hasCarPlayScene.register {
      { Container.shared.uiApplication().hasCarPlayScene }
    }
    isApplicationActive.register {
      { Container.shared.uiApplication().applicationState == .active }
    }
    isProtectedDataAvailable.register {
      { Container.shared.uiApplication().isProtectedDataAvailable }
    }
    loadArtwork.register {
      { url in try await Container.shared.imagePipeline().image(for: url) }
    }
    openEpisodeDetailSheet.register {
      { podcastEpisode in
        let sheet = Container.shared.sheet()
        sheet(id: podcastEpisode.id) {
          NavigationStack {
            EpisodeDetailView(
              viewModel: EpisodeDetailViewModel(episode: DisplayedEpisode(podcastEpisode))
            )
          }
        }
      }
    }
    openOPMLImportSheet.register {
      { viewModel, opmlFile in
        let sheet = Container.shared.sheet()
        sheet(id: "opml-import-\(opmlFile.id)") {
          OPMLImportSheet(viewModel: viewModel, opmlFile: opmlFile)
        }
      }
    }
    openPlayBarSheet.register {
      { viewModel in
        let sheet = Container.shared.sheet()
        sheet { PlayBarSheet(viewModel: viewModel) }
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
