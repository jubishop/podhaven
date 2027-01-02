// Copyright Justin Bishop, 2026

import FactoryKit
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("of play bar layout tests", .container, .timeLimit(.minutes(5)))
@MainActor struct PlayBarLayoutTests {
  @DynamicInjected(\.sharedState) private var sharedState

  @Test("the play bar stops growing at the largest text size its fixed height fits")
  func playBarLimitsItsTextSize() async throws {
    sharedState.$playbackStatus.new(.loading("Episode"))

    #expect(try await contentSize(ofBarAt: .large) == .large)
    #expect(try await contentSize(ofBarAt: .accessibility1) == .accessibilityMedium)
    #expect(try await contentSize(ofBarAt: .accessibility5) == .accessibilityMedium)
  }

  @Test("the stopped play bar keeps its label on one line when it is narrow")
  func stoppedPlayBarKeepsItsLabelOnOneLine() async throws {
    sharedState.$playbackStatus.new(.stopped)

    let narrow = try await height(ofBarIn: 180)
    let wide = try await height(ofBarIn: 390)

    #expect(narrow <= wide)
  }

  @Test("the play sheet's small controls take a second row when one is too wide")
  func playSheetControlsWrapInANarrowSheet() async throws {
    let podcastEpisode = try await Create.podcastEpisode()
    sharedState.$onDeck.new(OnDeck(from: podcastEpisode))
    sharedState.$playbackStatus.new(.paused)

    let roomy = try await contentWidth(ofSheetIn: 390)
    let narrow = try await contentWidth(ofSheetIn: 280)

    // The screen's scale can round a width up by part of a point.
    #expect(roomy < 391)
    #expect(narrow < 281)
  }

  @Test("the small play sheet grows when half the screen can't hold its controls")
  func smallPlaySheetFitsItsControls() async throws {
    try await showEpisodeWithChapters()

    let short = try await heightAfterGrowing(inWindowOfHeight: 480)
    let taller = try await heightAfterGrowing(inWindowOfHeight: 540)

    #expect(abs(short - taller) <= 1, "The sheet grew to \(short) and \(taller) points")
  }

  @Test("the small play sheet keeps its height through a moment without room, as in a fold")
  func smallPlaySheetIgnoresAMomentWithoutRoom() async throws {
    try await showEpisodeWithChapters()

    let room = SheetRoom()
    let (opened, restored) = try await withPlaySheet(inWindowOfHeight: 1200, room: room) {
      _,
      heights in
      let opened = try await firstHeight(in: heights) { $0 > 0 }
      room.height = 150
      _ = try await firstHeight(in: heights) { $0 <= 150 }
      room.height = nil
      return (opened, try await firstHeight(in: heights) { $0 > 150 })
    }

    #expect(abs(opened - restored) <= 1, "The sheet went from \(opened) to \(restored) points")
  }

  @Test("the small play sheet grows when it settles too short for its controls, as after a fold")
  func smallPlaySheetGrowsOnceItSettlesShorter() async throws {
    Container.shared.sleeper.context(.test) { NoWaitSleeper() }
    try await showEpisodeWithChapters()

    let (shortened, grown) = try await withPlaySheet(inWindowOfHeight: 1200, room: SheetRoom()) {
      window,
      heights in
      let opened = try await firstHeight(in: heights) { $0 > 0 }
      window.frame.size.height = 480
      let shortened = try await firstHeight(in: heights) { $0 < opened }
      return (shortened, try await firstHeight(in: heights) { $0 > shortened })
    }

    #expect(grown > shortened)
  }

  // Layout can round the controls and the sheet they fill apart at fractional heights.
  @Test(
    "the small play sheet stays half the screen when its controls fit",
    arguments: stride(from: 440.1, to: 441.3, by: 0.1).map { CGFloat($0) }
  )
  func smallPlaySheetStaysHalfTheScreen(openingHeight: CGFloat) async throws {
    try await showEpisodeWithChapters()

    let room = SheetRoom()
    room.height = openingHeight
    let released = try await withPlaySheet(inWindowOfHeight: 1200, room: room) { _, heights in
      _ = try await firstHeight(in: heights) { $0 > 0 }
      room.height = nil
      return try await firstHeight(in: heights) { $0 > openingHeight + 1 }
    }

    #expect(released > openingHeight + 1)
  }

  private func showEpisodeWithChapters() async throws {
    let podcastEpisode = try await Create.podcastEpisode(
      Create.unsavedEpisode(duration: .minutes(10), description: "1:00 Start 3:00 Middle")
    )
    sharedState.$onDeck.new(OnDeck(from: podcastEpisode))
    sharedState.$playbackStatus.new(.paused)
  }

  // The bar's spinner shows which text size reaches the bar's content.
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

  private func height(ofBarIn width: CGFloat) async throws -> CGFloat {
    let host = TestHostingController(rootView: PlayBar(viewModel: PlayBarViewModel()))
    let size = CGSize(width: width, height: 200)
    return try await withHostedTestWindow(host, size: size) { _ in
      host.sizeThatFits(in: size).height
    }
  }

  private func contentWidth(ofSheetIn width: CGFloat) async throws -> CGFloat {
    let host = TestHostingController(rootView: PlayBarSheet(viewModel: PlayBarViewModel()))
    let size = CGSize(width: width, height: 844)
    return try await withHostedTestWindow(host, size: size) { _ in
      host.sizeThatFits(in: size).width
    }
  }

  private func heightAfterGrowing(inWindowOfHeight height: CGFloat) async throws -> CGFloat {
    try await withPlaySheet(inWindowOfHeight: height, room: SheetRoom()) { _, heights in
      let opened = try await firstHeight(in: heights) { $0 > 0 }
      return try await firstHeight(in: heights) { $0 > opened }
    }
  }

  // Presents the play sheet in a narrow window and passes on each height it takes.
  private func withPlaySheet<Value>(
    inWindowOfHeight height: CGFloat,
    room: SheetRoom,
    _ body: @MainActor (UIWindow, AsyncStream<CGFloat>) async throws -> Value
  ) async throws -> Value {
    let (heights, continuation) = AsyncStream.makeStream(of: CGFloat.self)
    let viewModel = PlayBarViewModel()
    let root = Color.clear.sheet(isPresented: .constant(true)) {
      SqueezablePlaySheet(viewModel: viewModel, room: room) { continuation.yield($0) }
    }
    let size = CGSize(width: 280, height: height)
    return try await withHostedTestWindow(TestHostingController(rootView: root), size: size) {
      window in
      defer { window.rootViewController?.dismiss(animated: false) }
      return try await body(window, heights)
    }
  }

  private func firstHeight(
    in heights: AsyncStream<CGFloat>,
    where matches: (CGFloat) -> Bool
  ) async throws -> CGFloat {
    for await height in heights where matches(height) { return height }
    throw CancellationError()
  }

  private func descendants(of view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap(descendants)
  }
}

private struct NoWaitSleeper: Sleepable {
  func sleep(for duration: Duration) async throws {}
}

@Observable @MainActor private final class SheetRoom {
  var height: CGFloat?
}

private struct SqueezablePlaySheet: View {
  let viewModel: PlayBarViewModel
  let room: SheetRoom
  let onHeightChange: (CGFloat) -> Void

  var body: some View {
    PlayBarSheet(viewModel: viewModel)
      .onGeometryChange(for: CGFloat.self) { proxy in
        proxy.size.height
      } action: { height in
        onHeightChange(height)
      }
      .frame(height: room.height)
  }
}
