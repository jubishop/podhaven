// Copyright Justin Bishop, 2026

import PodHavenData
import PodHavenKitTesting
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("Hosted test window lifecycle", .container, .timeLimit(.minutes(5)))
@MainActor struct HostedTestWindowTests {
  private struct HostedStack: UIViewControllerRepresentable {
    let stack: UINavigationController

    func makeUIViewController(context: Context) -> UINavigationController { stack }
    func updateUIViewController(_ stack: UINavigationController, context: Context) {}
  }

  @Test("window scopes finish appearance before inspection and disappearance before returning")
  func balancedLifecycle() async throws {
    let host = TestHostingController(rootView: Text("Hosted lifecycle"))
    try await withHostedTestWindow(host) { window in
      #expect(host.appeared.isOpen)
      #expect(host.view.window === window)
    }
    #expect(host.disappeared.isOpen)
    #expect(host.view.window == nil)
  }

  @Test("throwing inspection still finishes the hosted lifecycle")
  func throwingInspection() async throws {
    let host = TestHostingController(rootView: Text("Throwing inspection"))
    await #expect(throws: TestError.self) {
      try await withHostedTestWindow(host) { _ in
        #expect(host.appeared.isOpen)
        throw TestError.simulatedFailure
      }
    }
    #expect(host.disappeared.isOpen)
    #expect(host.view.window == nil)
  }

  @Test("a push still running when inspection returns ends before the window closes")
  func runningPush() async throws {
    let stack = UINavigationController(rootViewController: UIViewController())
    let pushed = TestHostingController(rootView: Text("Pushed"))
    try await withHostedTestWindow(TestHostingController(rootView: HostedStack(stack: stack))) {
      _ in
      stack.pushViewController(pushed, animated: true)
      #expect(stack.transitionCoordinator != nil)
      #expect(!pushed.appeared.isOpen)
    }
    #expect(pushed.appeared.isOpen)
  }
}
