// Copyright Justin Bishop, 2026

import AppTelemetry
import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of the problem reports switch in Settings", .container)
@MainActor final class SettingsProblemReportsTests {
  @DynamicInjected(\.alert) private var alert
  @DynamicInjected(\.problemReports) private var problemReports

  @Test("the problem reports switch starts on and turns reports off and on")
  func problemReportsSwitch() {
    let viewModel = SettingsViewModel()
    #expect(viewModel.sendsProblemReports)

    viewModel.sendsProblemReports = false
    #expect(!viewModel.sendsProblemReports)
    #expect(problemReports.choice == .off)

    viewModel.sendsProblemReports = true
    #expect(viewModel.sendsProblemReports)
    #expect(problemReports.isOn)
    #expect(alert.config == nil)
  }

  @Test("a problem reports choice that can't be saved alerts and still takes effect")
  func unsavedProblemReportsChoiceAlerts() throws {
    let fileManager = try #require(Container.shared.fileManager() as? FakeFileManager)
    fileManager.setWriteError(
      CocoaError(.fileWriteOutOfSpace),
      for: ProblemReports.choiceFileURL
    )
    let viewModel = SettingsViewModel()

    viewModel.sendsProblemReports = false

    #expect(!viewModel.sendsProblemReports)
    #expect(alert.config != nil)
  }
}
