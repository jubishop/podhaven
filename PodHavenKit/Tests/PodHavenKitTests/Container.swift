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
    openOPMLImportSheet.context(.test) { [unowned self] in
      let appServices = self.fakeAppServices()
      return { _, opmlFile in appServices.openedOPMLImports { $0.append(opmlFile.id) } }
    }
    prepareForBackgroundRefresh.context(.test) { [unowned self] in
      self.fakeAppServices().prepareForBackgroundRefresh
    }
    reportOPMLParseFailure.context(.test) { { _, _, _ in } }
    requestNotificationAuthorization.context(.test) { [unowned self] in
      let appServices = self.fakeAppServices()
      return { appServices.notificationAuthorizationRequests { $0 += 1 } }
    }
    prepareForPlayback.context(.test) { {} }
    applicationStateName.context(.test) { { "active" } }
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
