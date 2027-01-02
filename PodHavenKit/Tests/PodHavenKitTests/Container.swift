// Copyright Justin Bishop, 2027

public import FactoryKit
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

extension Container: @retroactive AutoRegistering {
  public func autoRegister() {
    registerKitFakes()
    // A package's tests run outside the app, so they have no app bundle.
    mainBundle.context(.test) { FakeBundle() }
    isApplicationActive.context(.test) { [unowned self] in
      let appServices = self.fakeAppServices()
      return { appServices.isApplicationActive() }
    }
    notifyOfNewEpisodes.context(.test) { [unowned self] in
      let appServices = self.fakeAppServices()
      return { podcast, episodes in await appServices.notify(of: episodes, in: podcast) }
    }
    prepareForBackgroundRefresh.context(.test) { [unowned self] in
      self.fakeAppServices().prepareForBackgroundRefresh
    }
    prepareForPlayback.context(.test) { {} }
    applicationStateName.context(.test) { { "active" } }
    showAlert.context(.test) { [unowned self] in
      let alert = self.fakeAlert()
      return { title, message in alert.show(title: title, message: message) }
    }
    #if canImport(UIKit)
    loadArtwork.context(.test) { [unowned self] in self.fakeArtworkLoader().load }
    #endif
    startBackgroundTask.context(.test) { [unowned self] in
      let backgroundTasks = self.fakeBackgroundTasks()
      return { name, onExpiration in backgroundTasks.start(name, onExpiration: onExpiration) }
    }
  }
}

extension SuiteTrait where Self == TestContainerTrait {
  static var container: Self { Self() }
}
