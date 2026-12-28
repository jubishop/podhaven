// Copyright Justin Bishop, 2026

import FactoryKit
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("of play bar layout tests", .container)
@MainActor struct PlayBarLayoutTests {
  @DynamicInjected(\.sharedState) private var sharedState

  @Test("the play bar stops growing at the largest text size its fixed height fits")
  func playBarLimitsItsTextSize() async throws {
    sharedState.$playbackStatus.new(.loading("Episode"))

    #expect(try await contentSize(ofBarAt: .large) == .large)
    #expect(try await contentSize(ofBarAt: .accessibility1) == .accessibilityMedium)
    #expect(try await contentSize(ofBarAt: .accessibility5) == .accessibilityMedium)
  }

  // My Mac renders text at the default size, so read the size that reaches the bar's spinner.
  private func contentSize(
    ofBarAt size: DynamicTypeSize
  ) async throws -> UIContentSizeCategory {
    let host = TestHostingController(
      rootView: PlayBar(viewModel: PlayBarViewModel()).environment(\.dynamicTypeSize, size)
    )
    return try await withHostedTestWindow(host) { _ in
      let spinner = try #require(
        descendants(of: host.view).compactMap { $0 as? UIActivityIndicatorView }.first,
        "The loading play bar shows no spinner"
      )
      return spinner.traitCollection.preferredContentSizeCategory
    }
  }

  private func descendants(of view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap(descendants)
  }
}
