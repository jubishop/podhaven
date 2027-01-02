// Copyright Justin Bishop, 2027

import PodHavenData
import PodHavenKit

@testable import PodHaven

extension AppDB {
  // Publishes the library's Siri catalog as launching the database does.
  func startSiriCatalog(_ file: SiriCatalogFile) {
    startSiriCatalog(file, hooks: .app())
  }
}
