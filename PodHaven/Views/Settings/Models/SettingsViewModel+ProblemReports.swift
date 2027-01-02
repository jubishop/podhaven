// Copyright Justin Bishop, 2027

import FactoryKit
import Logging
import PodHavenData
import PodHavenKit

// Problem reports need Sentry, which the package doesn't link.
extension SettingsViewModel {
  private static let log = Log.as(LogSubsystem.SettingsView.main)

  var sendsProblemReports: Bool {
    get { Container.shared.problemReports().isOn }
    set {
      do {
        try Container.shared.problemReports().turn(on: newValue)
      } catch {
        Self.log.caughtError("sendsProblemReports: save failed \(newValue)", error)
        let alert = Container.shared.alert()
        alert(
          """
          Your choice couldn't be saved, so it lasts only until PodHaven next opens. \
          Check that there is free space, then try again.
          """
        )
      }
    }
  }
}
