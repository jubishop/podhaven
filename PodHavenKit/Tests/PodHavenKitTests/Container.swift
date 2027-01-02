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
    applicationStateName.context(.test) { [unowned self] in
      let appServices = self.fakeAppServices()
      return { appServices.applicationStateName() }
    }
    hasCarPlayScene.context(.test) { [unowned self] in
      let appServices = self.fakeAppServices()
      return { appServices.hasCarPlayScene() }
    }
    isProtectedDataAvailable.context(.test) { [unowned self] in
      let appServices = self.fakeAppServices()
      return { appServices.isProtectedDataAvailable() }
    }
    isApplicationActive.context(.test) { [unowned self] in
      let appServices = self.fakeAppServices()
      return { appServices.isApplicationActive() }
    }
    openEpisodeDetailSheet.context(.test) { [unowned self] in
      let appServices = self.fakeAppServices()
      return { podcastEpisode in appServices.openedEpisodeDetails { $0.append(podcastEpisode.id) } }
    }
    openOPMLImportSheet.context(.test) { [unowned self] in
      let appServices = self.fakeAppServices()
      return { _, opmlFile in appServices.openedOPMLImports { $0.append(opmlFile.id) } }
    }
    openPlayBarSheet.context(.test) { [unowned self] in
      let appServices = self.fakeAppServices()
      return { _ in appServices.openedPlayBarSheets { $0 += 1 } }
    }
    prepareForBackgroundRefresh.context(.test) { [unowned self] in
      self.fakeAppServices().prepareForBackgroundRefresh
    }
    prepareForPlayback.context(.test) { {} }
    endEditing.context(.test) { {} }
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
