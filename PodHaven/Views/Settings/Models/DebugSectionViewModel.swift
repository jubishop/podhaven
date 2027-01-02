// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Logging
import PodHavenData
import PodHavenKit
import SwiftUI

@Observable @MainActor final class DebugSectionViewModel {
  @ObservationIgnored @DynamicInjected(\.alert) private var alert
  @ObservationIgnored @DynamicInjected(\.appDB) private var appDB
  @ObservationIgnored @DynamicInjected(\.bgTaskScheduler) private var bgTaskScheduler
  @ObservationIgnored @DynamicInjected(\.contextualEmbedding) private var contextualEmbedding
  @ObservationIgnored @DynamicInjected(\.recommendationRepo) private var recommendationRepo
  @ObservationIgnored @DynamicInjected(\.userSettings) private var userSettings

  private static let log = Log.as(LogSubsystem.SettingsView.main)

  private(set) var pendingEmbeddings: Int?
  private(set) var dbStats: AppDB.FileStats?

  var enableWriteProbe: Binding<Bool> { userSettings.$enableWriteProbe.binding }

  func loadPendingEmbeddings() async {
    do {
      let ids = try await recommendationRepo.episodesNeedingEmbeddings(
        revision: contextualEmbedding.revision
      )
      pendingEmbeddings = ids.count
    } catch {
      Self.log.caughtError("Failed to count pending embeddings", error)
    }
  }

  func loadDBStats() async {
    do {
      dbStats = try await appDB.fileStats()
    } catch {
      Self.log.caughtError("Failed to read database file stats", error)
    }
  }

  func showPendingBackgroundTasks() {
    let alert = alert
    bgTaskScheduler.getPendingTaskRequests { requests in
      let formatted = BackgroundTaskScheduler.formatPendingTasks(requests)
      Task { @MainActor in
        alert(
          title: "Pending Tasks",
          """
          Pending Background Tasks:
            \(formatted)
          """
        )
      }
    }
  }
}
