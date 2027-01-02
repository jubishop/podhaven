// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKitTesting
import SwiftUI
import Testing

@testable import PodHaven

@Suite("of the app's launch milestones", .container)
struct LaunchMilestoneTests {
  private static let processStart = Date(timeIntervalSince1970: 1_790_000_000)

  // A fresh timeline stands in for the next launch of the process.
  private func launch(pid: Int32, startingAfter seconds: TimeInterval) -> LaunchTimeline {
    let start = Self.processStart.addingTimeInterval(seconds)
    Container.shared.launchProcess.register {
      LaunchProcess(pid: pid, start: start, prewarmed: false)
    }
    Container.shared.launchTimeline.reset(.scope)
    return Container.shared.launchTimeline()
  }

  @Test("launching the database marks its migrations and its Siri catalog publication")
  func databaseLaunchIsMarked() async throws {
    _ = launch(pid: 501, startingAfter: 0)
    let appDB = try AppDB.launch(
      path: TestFiles.uniqueURL().path,
      siriCatalogFile: Container.shared.siriCatalogFile()
    )
    try await appDB.siriCatalogPublished()

    let next = launch(pid: 502, startingAfter: 60)
    let context = next.crashContext(pid: 501, endingBy: Self.processStart + 30)

    let milestones = try #require(context["millisecondsAfterOrigin"] as? [String: Int])
    #expect(
      Set(milestones.keys) == [
        "databaseMigrated", "siriCatalogPublicationStarted", "siriCatalogPublicationFinished",
      ]
    )
    #expect(context["lastMilestone"] as? String == "siriCatalogPublicationFinished")
  }

  @Test("the phone scene marks its first phase and the end of handling it")
  @MainActor func firstScenePhaseIsMarked() async throws {
    _ = launch(pid: 601, startingAfter: 0)
    let sharedState = Container.shared.sharedState()
    let host = TestHostingController(
      rootView: PhoneSceneView(appDelegate: AppDelegate()).environment(\.scenePhase, .inactive)
    )
    try await withHostedTestWindow(host) { _ in
      try await Wait.until(
        { sharedState.scenePhase == .inactive },
        { "Phone scene did not publish its first phase" }
      )
    }

    let next = launch(pid: 602, startingAfter: 60)
    let context = next.crashContext(pid: 601, endingBy: Self.processStart + 30)

    let milestones = try #require(context["millisecondsAfterOrigin"] as? [String: Int])
    #expect(Set(milestones.keys) == ["firstScenePhase", "firstScenePhaseHandled"])
    #expect(context["lastMilestone"] as? String == "firstScenePhaseHandled")
  }
}
