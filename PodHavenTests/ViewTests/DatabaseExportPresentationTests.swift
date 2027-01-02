// Copyright Justin Bishop, 2026

import FactoryKit
import PodHavenData
import PodHavenKitTesting
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("of database export presentation tests", .container, .timeLimit(.minutes(1)))
@MainActor struct DatabaseExportPresentationTests {
  // UIKit adds a view to the window for each presentation.
  private final class PresentationWindow: UIWindow {
    let presented = AsyncLatch<Void>()

    override func didAddSubview(_ subview: UIView) {
      super.didAddSubview(subview)
      if rootViewController?.presentedViewController != nil { presented.open() }
    }
  }

  @Test("the share sheet opens while the Share Database row is scrolled off screen")
  func shareSheetOpensWithRowOffScreen() async throws {
    let scene = try #require(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    )
    let host = TestHostingController(rootView: SettingsView())
    let window = PresentationWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    window.rootViewController = host
    window.makeKeyAndVisible()
    defer {
      host.dismiss(animated: false)
      window.isHidden = true
      window.rootViewController = nil
    }
    host.view.layoutIfNeeded()
    try await host.appeared.wait()

    await Container.shared.databaseExportViewModel().startSharing()

    try await window.presented.wait()
  }
}
