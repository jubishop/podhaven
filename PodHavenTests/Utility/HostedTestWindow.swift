// Copyright Justin Bishop, 2026

import PodHavenData
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@MainActor
final class TestHostingController<Content: View>: UIHostingController<Content> {
  let appeared = AsyncLatch<Void>()
  let disappeared = AsyncLatch<Void>()

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    appeared.open()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    disappeared.open()
  }
}

@MainActor
func withHostedTestWindow<Content: View, Value>(
  _ host: TestHostingController<Content>,
  size: CGSize = CGSize(width: 390, height: 844),
  _ body: @MainActor (UIWindow) async throws -> Value
) async throws -> Value {
  let scene = try #require(
    UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
  )
  let window = UIWindow(windowScene: scene)
  window.frame = CGRect(origin: .zero, size: size)
  window.rootViewController = host
  window.makeKeyAndVisible()
  defer {
    window.isHidden = true
    window.rootViewController = nil
  }
  // Resolve the first layout inside the test's isolated dependency context.
  host.view.layoutIfNeeded()
  try await host.appeared.wait()
  host.view.layoutIfNeeded()

  let result: Result<Value, any Error>
  do {
    result = .success(try await body(window))
  } catch {
    result = .failure(error)
  }

  try await waitForTransitions(in: host)
  window.isHidden = true
  window.rootViewController = nil
  try await host.disappeared.wait()
  return try result.get()
}

// Closing a window while a push still runs in it can leave UIKit's appearance calls unbalanced.
@MainActor
private func waitForTransitions(in host: UIViewController) async throws {
  while let transition = runningTransition(in: host) {
    let ended = AsyncLatch<Void>()
    transition.animate(alongsideTransition: nil) { _ in ended.open() }
    try await ended.wait()
  }
}

@MainActor
private func runningTransition(
  in controller: UIViewController
) -> (any UIViewControllerTransitionCoordinator)? {
  if let transition = controller.transitionCoordinator { return transition }
  for next in controller.children + [controller.presentedViewController].compactMap(\.self) {
    if let transition = runningTransition(in: next) { return transition }
  }
  return nil
}
