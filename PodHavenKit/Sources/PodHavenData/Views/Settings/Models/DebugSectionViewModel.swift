// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Logging
public import Observation
import PodHavenKit
public import SwiftUI

@Observable @MainActor public final class DebugSectionViewModel {
  @ObservationIgnored @DynamicInjected(\.alert) private var alert
  @ObservationIgnored @DynamicInjected(\.appDB) private var appDB
  @ObservationIgnored @DynamicInjected(\.bgTaskScheduler) private var bgTaskScheduler
  @ObservationIgnored @DynamicInjected(\.contextualEmbedding) private var contextualEmbedding
  @ObservationIgnored @DynamicInjected(\.recommendationRepo) private var recommendationRepo
  @ObservationIgnored @DynamicInjected(\.userSettings) private var userSettings

  private static let log = Log.as(LogSubsystem.SettingsView.main)

  public private(set) var pendingEmbeddings: Int?
  public private(set) var dbStats: AppDB.FileStats?

  public var enableWriteProbe: Binding<Bool> { userSettings.$enableWriteProbe.binding }

  public init() {}

  public func loadPendingEmbeddings() async {
    do {
      let ids = try await recommendationRepo.episodesNeedingEmbeddings(
        revision: contextualEmbedding.revision
      )
      pendingEmbeddings = ids.count
    } catch {
      Self.log.caughtError("Failed to count pending embeddings", error)
    }
  }

  public func loadDBStats() async {
    do {
      dbStats = try await appDB.fileStats()
    } catch {
      Self.log.caughtError("Failed to read database file stats", error)
    }
  }

  public func showPendingBackgroundTasks() {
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
