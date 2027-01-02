// Copyright Justin Bishop, 2026

import FactoryKit
import Logging
import PodHavenData
import PodHavenKitTesting
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

// Recreates a layout feedback loop: each layout of the container flips the safe area of the
// stack's navigation controller and dirties the container again. The stack root then takes its
// insets from that parent on every pass, all within one layout pass and one run-loop turn.
@MainActor private final class SafeAreaFlippingController: UIViewController {
  private let child: UIViewController
  private var remainingFlips = 0

  init(child: UIViewController) {
    self.child = child
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    addChild(child)
    view.addSubview(child.view)
    child.view.frame = view.bounds
    child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    child.didMove(toParent: self)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    guard remainingFlips > 0 else { return }
    remainingFlips -= 1
    let target = Self.navigationController(in: child) ?? child
    target.additionalSafeAreaInsets.top = target.additionalSafeAreaInsets.top == 0 ? 50 : 0
    view.setNeedsLayout()
  }

  private static func navigationController(in controller: UIViewController) -> UIViewController? {
    if controller is UINavigationController { return controller }
    for child in controller.children {
      if let found = navigationController(in: child) { return found }
    }
    return nil
  }

  func flipSafeArea(times: Int) {
    remainingFlips = times
    view.setNeedsLayout()
    view.layoutIfNeeded()
  }
}

@MainActor private final class FlippingStackHolder {
  var controller: SafeAreaFlippingController?
}

private struct FlippingStack: UIViewControllerRepresentable {
  let holder: FlippingStackHolder

  func makeUIViewController(context: Context) -> SafeAreaFlippingController {
    let stack = UIHostingController(
      rootView: NavStack(manager: Container.shared.navigation().settings) {
        Color.clear
      }
    )
    let controller = SafeAreaFlippingController(child: stack)
    holder.controller = controller
    return controller
  }

  func updateUIViewController(_ controller: SafeAreaFlippingController, context: Context) {}
}

@Suite("NavStack layout loop detection", .container, .timeLimit(.minutes(5)))
@MainActor struct NavStackLayoutLoopTests {
  nonisolated private static let loopMessage = "Layout feedback loop detected"
  nonisolated private static let endMessage = "Layout feedback loop ended"

  @Test("a stack root whose safe area cycles within one layout pass logs the loop")
  func cyclingSafeAreaLogsLoop() async throws {
    let holder = FlippingStackHolder()
    let host = TestHostingController(rootView: FlippingStack(holder: holder))
    try await withHostedTestWindow(host) { _ in
      let controller = try #require(holder.controller)
      try await LogCapture.withSink { sink in
        controller.flipSafeArea(times: 60)

        let detections = sink.captured().filter { $0.message == Self.loopMessage }
        try #require(detections.count == 1, "Expected one loop record, got \(detections.count)")
        let detection = detections[0]
        #expect(detection.level == .error)
        #expect(detection.metadata["layoutLoop.role"] == "root")
        #expect(detection.metadata["layoutLoop.stackDepth"] == "0")
        let detectedCount = try #require(detection.metadata["layoutLoop.changes"])
        let detectedChanges = try #require(Int(detectedCount))
        #expect(detectedChanges > 1 && detectedChanges < 60)
        let geometries = try #require(detection.metadata["layoutLoop.geometries"])
        #expect(
          Set(geometries.components(separatedBy: " | ")).count == 2,
          "Expected the two alternating geometries, got \(geometries)"
        )

        try await Wait.until(
          { sink.captured().contains { $0.message == Self.endMessage } },
          { "The loop's end was never logged" }
        )
        let end = try #require(sink.captured().first { $0.message == Self.endMessage })
        let totalCount = try #require(end.metadata["layoutLoop.changes"])
        let totalChanges = try #require(Int(totalCount))
        #expect(totalChanges > detectedChanges)
        #expect(end.metadata["layoutLoop.role"] == "root")
      }
    }
  }

  @Test("an ordinary safe-area change logs no loop")
  func singleChangeLogsNothing() async throws {
    let holder = FlippingStackHolder()
    let host = TestHostingController(rootView: FlippingStack(holder: holder))
    try await withHostedTestWindow(host) { _ in
      let controller = try #require(holder.controller)
      LogCapture.withSink { sink in
        controller.flipSafeArea(times: 1)
        #expect(!sink.captured().contains { $0.message.hasPrefix("Layout feedback loop") })
      }
    }
  }
}
