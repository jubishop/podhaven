// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Logging
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing
import UIKit

@testable import PodHaven

@Suite("of diagnostic eligibility tests", .container, .timeLimit(.minutes(5)))
@MainActor struct DiagnosticEligibilityTests {
  private func configure(_ environment: EnvironmentType, personalDevice: Bool = true) {
    let identifier = personalDevice ? "6B915F57-D7FC-4249-8FAD-B71F5D362CEB" : UUID().uuidString
    Container.shared.uiDevice.register {
      FakeDevice(identifierForVendor: UUID(uuidString: identifier))
    }
    AppInfo.initializeEnvironment()
    AppInfo.environment = environment
  }

  private func memoryWarning() async throws -> (shown: Bool, logged: Bool) {
    Container.shared.memoryWarningMonitor.reset()
    Container.shared.notifier.reset()
    let alert = Container.shared.alert()
    alert.config = nil
    let handled = AsyncLatch<Void>()
    let onCapture: @Sendable (LogCapture.Captured) -> Void = { event in
      if event.message == "System memory warning received" { handled.open() }
    }
    return try await LogCapture.withSink(onCapture: onCapture) { sink in
      let monitor = Container.shared.memoryWarningMonitor()
      monitor.start()
      Container.shared.notifier()
        .continuation(for: UIApplication.didReceiveMemoryWarningNotification)
        .yield(Notification(name: UIApplication.didReceiveMemoryWarningNotification))
      try await handled.wait()
      return (
        alert.config != nil,
        sink.captured()
          .contains {
            $0.message == "System memory warning received" && $0.level == .notice
          }
      )
    }
  }

  @Test("personal memory warning remains logged without an App Store popup")
  func appStoreMemoryWarning() async throws {
    configure(.appStore)
    let result = try await memoryWarning()
    #expect(!result.shown)
    #expect(result.logged)
  }

  @Test(
    "eligible memory warning popup retains personal device restriction",
    arguments: [EnvironmentType.iPhoneDev, .macDev, .simulator, .testFlight],
    [true, false]
  )
  func eligibleMemoryWarning(_ environment: EnvironmentType, personalDevice: Bool) async throws {
    configure(environment, personalDevice: personalDevice)
    let result = try await memoryWarning()
    #expect(result.shown == personalDevice)
    #expect(result.logged)
  }

  @Test("delayed distribution detection keeps the popup off until TestFlight is confirmed")
  func delayedDetection() async throws {
    configure(.deployed)
    let requested = AsyncLatch<Void>()
    let (results, continuation) = AsyncStream<AppDistribution>.makeStream()
    Container.shared.appDistributor.register {
      {
        requested.open()
        for await result in results { return result }
        throw CancellationError()
      }
    }
    let detection = Task { await AppInfo.finalizeEnvironment() }
    defer {
      continuation.finish()
      detection.cancel()
    }
    try await requested.wait()

    #expect(AppInfo.environment == .deployed)
    let unresolvedWarning = try await memoryWarning()
    #expect(!unresolvedWarning.shown)
    #expect(unresolvedWarning.logged)

    continuation.yield(.testFlight)
    try await detection.valueUnlessCancelled()
    #expect(AppInfo.environment == .testFlight)
    let confirmedWarning = try await memoryWarning()
    #expect(confirmedWarning.shown)
    #expect(confirmedWarning.logged)
  }

  @Test("failed distribution lookup keeps the popup off")
  func failedDetection() async throws {
    configure(.deployed)
    Container.shared.appDistributor.register { { throw CocoaError(.fileReadUnknown) } }

    await AppInfo.finalizeEnvironment()

    #expect(AppInfo.environment == .appStore)
    let result = try await memoryWarning()
    #expect(!result.shown)
    #expect(result.logged)
  }
}
