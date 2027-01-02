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
    episodeAudio.context(.test) { [unowned self] in self.fakeEpisodeAudio().cachedURL(for:) }
  }
}

extension SuiteTrait where Self == TestContainerTrait {
  static var container: Self { Self() }
}
