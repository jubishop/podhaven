// Copyright Justin Bishop, 2026

import FactoryKit
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("of wide window layout tests", .container, .timeLimit(.minutes(1)))
@MainActor struct WideWindowLayoutTests {
  @DynamicInjected(\.iTunesServiceSession) private var iTunesServiceSession

  nonisolated private static let windowSize = CGSize(width: 951, height: 669)
  nonisolated private static let sideToolbarWidth: CGFloat = 84

  @Test(
    "search category chips stay out from under a toolbar at either side",
    arguments: [
      UIEdgeInsets(top: 0, left: 0, bottom: 0, right: sideToolbarWidth),
      UIEdgeInsets(top: 0, left: sideToolbarWidth, bottom: 0, right: 0),
    ]
  )
  func categoryChipsAvoidSideToolbar(insets: UIEdgeInsets) async throws {
    let session = try #require(iTunesServiceSession as? FakeDataFetchable)
    await session.setDefaultHandler { _ in throw URLError(.notConnectedToInternet) }

    let host = TestHostingController(rootView: SearchView(viewModel: SearchViewModel()))
    host.additionalSafeAreaInsets = insets
    try await withHostedTestWindow(host, size: Self.windowSize) { window in
      let chips = try #require(
        Self.scrollViews(in: window).first { $0.contentSize.width > window.bounds.width },
        "Found no scrolling category chips"
      )
      let frame = chips.convert(chips.bounds, to: window)
      let safeFrame = window.bounds.inset(by: insets)
      #expect(
        frame.minX >= safeFrame.minX - 0.5 && frame.maxX <= safeFrame.maxX + 0.5,
        "The chips scroll across \(frame), outside \(safeFrame)"
      )
    }
  }

  @Test(
    "episode details fit in a window of regular width without scrolling past the artwork",
    arguments: [UIUserInterfaceSizeClass.regular, .compact]
  )
  func episodeDetailsFitBesideArtwork(sizeClass: UIUserInterfaceSizeClass) async throws {
    let episode = UnsavedPodcastEpisode(
      unsavedPodcast: try Create.unsavedPodcast(),
      unsavedEpisode: try Create.unsavedEpisode()
    )
    let viewModel = EpisodeDetailViewModel(episode: DisplayedEpisode(episode))
    let host = TestHostingController(rootView: EpisodeDetailView(viewModel: viewModel))
    host.traitOverrides.horizontalSizeClass = sizeClass
    host.additionalSafeAreaInsets.right = Self.sideToolbarWidth
    try await withHostedTestWindow(host, size: Self.windowSize) { window in
      let scrollView = try #require(Self.scrollViews(in: window).first)
      let height = scrollView.contentSize.height
      switch sizeClass {
      case .regular:
        #expect(height < window.bounds.height, "The details take \(height) points")
      default:
        #expect(height > window.bounds.height, "The artwork isn't above the details")
      }
    }
  }

  private static func scrollViews(in view: UIView) -> [UIScrollView] {
    let nested = view.subviews.flatMap(scrollViews)
    guard let scrollView = view as? UIScrollView, !(view is UICollectionView) else { return nested }
    return [scrollView] + nested
  }
}
