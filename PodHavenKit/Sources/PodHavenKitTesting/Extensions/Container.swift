// Copyright Justin Bishop, 2027

public import FactoryKit
import PodHavenKit

extension Container {
  // Registers a fake for each system service that PodHavenKit declares. A test target's
  // `autoRegister()` calls this first and then registers fakes for its own services. The container
  // stores these registrations, so they capture it unowned: a strong capture would keep each test's
  // container, and everything it caches, alive until the test process exits.
  public func registerKitFakes() {
    // Debug circular-dependency checks hold one process-wide lock across every resolution,
    // serializing concurrent tests behind each other's dependency construction.
    manager.circularDependencyTesting = false
    LogCapture.installOnce()

    continuousClockNow.context(.test) { [unowned self] in
      let clock = self.fakeContinuousClock()
      return { clock.now }
    }
    .scope(.cached)
    dateProvider.context(.test) { [unowned self] in self.fakeDate() }.scope(.cached)
    fileManager.context(.test) { [unowned self] in self.fakeFileManager() }.scope(.cached)
    standardDefaults.context(.test) { [unowned self] in self.fakeStandardDefaults() }.scope(.cached)
    sharedDefaults.context(.test) { [unowned self] in self.fakeSharedDefaults() }.scope(.cached)
  }
}
