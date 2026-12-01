// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Logging

@Observable @MainActor final class SettingsViewModel {
  @ObservationIgnored @DynamicInjected(\.alert) private var alert
  @ObservationIgnored @DynamicInjected(\.queue) private var queue
  @ObservationIgnored @DynamicInjected(\.userSettings) private var userSettings

  private static let log = Log.as(LogSubsystem.SettingsView.main)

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
