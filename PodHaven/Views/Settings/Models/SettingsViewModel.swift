// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Logging
import PodHavenData
import PodHavenKit

@Observable @MainActor final class SettingsViewModel {
  @ObservationIgnored @DynamicInjected(\.alert) private var alert
  @ObservationIgnored @DynamicInjected(\.problemReports) private var problemReports
  @ObservationIgnored @DynamicInjected(\.queue) private var queue
  @ObservationIgnored @DynamicInjected(\.userSettings) private var userSettings

  private static let log = Log.as(LogSubsystem.SettingsView.main)

  var sendsProblemReports: Bool {
    get { problemReports.isOn }
    set {
      do {
        try problemReports.turn(on: newValue)
      } catch {
        Self.log.caughtError("sendsProblemReports: save failed \(newValue)", error)
        alert(
          """
          Your choice couldn't be saved, so it lasts only until PodHaven next opens. \
          Check that there is free space, then try again.
          """
        )
      }
    }
  }

  func commitMaxQueueLength(_ maxQueueLength: Int) {
    userSettings.$maxQueueLength.new(maxQueueLength)
    Task {
      do {
        try await queue.enforceMaxQueueLength()
      } catch {
        Self.log.caughtError("maxQueueLength: enforce failed \(maxQueueLength)", error)
        guard ErrorKit.isRemarkable(error) else { return }
        alert(ErrorKit.message(for: error))
      }
    }
  }
}
