// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import Observation
import PodHavenData
import PodHavenKitTesting
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("of large text layout tests", .container, .timeLimit(.minutes(5)))
@MainActor struct LargeTextLayoutTests {
  // A narrow row stands in for large text, so both heights share a text size.
  nonisolated private static let wideWidth: CGFloat = 390

  private static let pubDate = Calendar.current.date(
    from: DateComponents(year: 2026, month: 12, day: 25, hour: 12)
  )

  // MARK: - List Rows

  @Test("an episode row keeps its date and duration on one line when they barely fit")
  func episodeRowKeepsMetadataOnOneLine() async throws {
    let row = EpisodeListView(
      episode: UnsavedPodcastEpisode(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisode: try Create.unsavedEpisode(
          title: "Title",
          pubDate: Self.pubDate,
          duration: .seconds(734),
          rating: .liked
        )
      )
    )
    try await Self.expectSameHeight(of: row, narrowWidth: 220)
  }

  @Test(
    "a podcast row keeps its date and episode count on one line when they barely fit",
    arguments: [nil, FreshnessCadence.weekly]
  )
  func podcastRowKeepsMetadataOnOneLine(cadence: FreshnessCadence?) async throws {
    let row = PodcastListView(
      podcastWithMetadata: PodcastWithEpisodeMetadata(
        podcast: try Create.unsavedPodcast(title: "Title"),
        episodeCount: 1275,
        mostRecentEpisodeDate: Self.pubDate,
        resolvedFreshnessCadence: cadence
      )
    )
    try await Self.expectSameHeight(of: row, narrowWidth: 210)
  }

  private static func expectSameHeight(
    of row: some View,
    narrowWidth: CGFloat
  ) async throws {
    let wide = try await rowHeight(of: row, width: wideWidth)
    let narrow = try await rowHeight(of: row, width: narrowWidth)
    #expect(
      abs(narrow - wide) <= 1,
      "The row went from \(wide) to \(narrow) points tall when narrowed to \(narrowWidth) points"
    )
  }

  private static func rowHeight(of row: some View, width: CGFloat) async throws -> CGFloat {
    let host = TestHostingController(rootView: row)
    return try await withHostedTestWindow(host) { _ in
      host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }
  }

  // MARK: - Episode Detail

  enum ScoreRow: CaseIterable {
    case similarity
    case pending
  }

  @Test(
    "an episode's score moves under its label, still on one line each, when both don't fit",
    arguments: ScoreRow.allCases
  )
  func scoreMovesUnderItsLabel(row: ScoreRow) async throws {
    // A warm engine keeps the seeded similarity score on screen when the episode is scored again.
    let (_, signalEpisodes) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      ratings: [.loved, .liked, .liked]
    )
    try await RecommendationHelpers.embedEpisodes(signalEpisodes)
    _ = try await RecommendationHelpers.startAndWaitForScores(for: signalEpisodes)

    let wide = try await Self.scoreHeight(of: row, width: Self.wideWidth)
    let narrow = try await Self.scoreHeight(of: row, width: 162)
    let lineHeight = UIFont.preferredFont(forTextStyle: .headline).lineHeight
    #expect(
      narrow > wide + lineHeight / 2,
      "The \(row) score kept its \(wide)-point height, so it didn't move under its label"
    )
    #expect(
      narrow < wide + lineHeight * 2,
      "The \(row) score went from \(wide) to \(narrow) points tall, more than one line for its value"
    )
  }

  // A finished episode shows no score, so the rest of the page takes the difference.
  private static func scoreHeight(of row: ScoreRow, width: CGFloat) async throws -> CGFloat {
    let scored = try await detailHeight(of: row, finished: false, width: width)
    let unscored = try await detailHeight(of: row, finished: true, width: width)
    return scored - unscored
  }

  private static func detailHeight(
    of row: ScoreRow,
    finished: Bool,
    width: CGFloat
  ) async throws -> CGFloat {
    let episode = UnsavedPodcastEpisode(
      unsavedPodcast: try Create.unsavedPodcast(title: "Podcast"),
      unsavedEpisode: try Create.unsavedEpisode(
        title: "Title",
        pubDate: pubDate,
        finishDate: finished ? pubDate : nil
      )
    )
    let viewModel =
      switch row {
      case .similarity:
        EpisodeDetailViewModel(listedEpisode: ListedEpisode(episode), similarityScore: 0.87)
      case .pending:
        EpisodeDetailViewModel(
          episode: DisplayedEpisode(try await Create.podcastEpisode(episode))
        )
      }
    let host = TestHostingController(rootView: EpisodeDetailView(viewModel: viewModel))
    return try await withHostedTestWindow(host, size: CGSize(width: width, height: 800)) { window in
      if !finished {
        for await isShown in Observations({ viewModel.displayedScore != nil }) where isShown {
          break
        }
      }
      host.view.setNeedsLayout()
      host.view.layoutIfNeeded()
      let scrollView = try #require(
        descendants(of: window).compactMap { $0 as? UIScrollView }.first
      )
      return scrollView.contentSize.height
    }
  }

  // MARK: - Chips

  private final class ChipMarkerView: UIView {}

  private struct ChipMarker: UIViewRepresentable {
    func makeUIView(context: Context) -> ChipMarkerView { ChipMarkerView() }
    func updateUIView(_ uiView: ChipMarkerView, context: Context) {}
  }

  @Test("a chip wider than its row wraps its text instead of running past the edge")
  func wideChipStaysInsideItsRow() async throws {
    let width: CGFloat = 80
    let host = TestHostingController(
      rootView: FlowLayout {
        ForEach(["Fresh", "Preferred podcast"], id: \.self) { title in
          Text(title)
            .background { ChipMarker() }
        }
      }
      .frame(width: width)
    )
    try await withHostedTestWindow(host) { _ in
      let chips = Self.descendants(of: host.view)
        .filter { $0 is ChipMarkerView }
        .map(\.bounds.size)
        .sorted { $0.height < $1.height }
      try #require(chips.count == 2, "Found \(chips.count) chips")
      #expect(
        chips.allSatisfy { $0.width <= width },
        "The chips are \(chips) in a \(width)-point row"
      )
      #expect(chips[1].height > chips[0].height * 1.5, "The wide chip didn't wrap: \(chips)")
    }
  }

  @Test("a chip's rounded ends don't cut into tall content")
  func tallChipKeepsItsContentWhole() throws {
    let size = CGSize(width: 100, height: 60)
    let chip = try Self.alphaRows(
      of: Color.black
        .frame(width: size.width, height: size.height)
        .tagCapsule(color: .clear)
    )
    let drawn = chip.joined().count { $0 == .max }
    #expect(
      CGFloat(drawn) == size.width * size.height * Self.renderScale * Self.renderScale,
      "The chip drew \(drawn) pixels of its content"
    )
  }

  // MARK: - Hub Rows

  @Test("a hub row's word moves under its icon rather than breaking beside it")
  func hubRowKeepsWordWhole() throws {
    let title = "Unsubscribed"
    let word = try Self.lastLineWidth(of: Text(title))
    let label = try Self.lastLineWidth(
      of: LucideLabel(icon: .zap, title: title)
        .frame(width: word + 12)
    )
    #expect(
      abs(label - word) <= 1,
      "The row's last line is \(label) points wide, but \(title) takes \(word)"
    )
  }

  private static func lastLineWidth(of view: some View) throws -> CGFloat {
    let columnsByRow = try alphaRows(of: view)
      .map { row in row.indices.filter { row[$0] > 0 } }
    let lastLine = columnsByRow.reversed().drop { $0.isEmpty }.prefix { !$0.isEmpty }
    let columns = lastLine.flatMap { $0 }
    let first = try #require(columns.min(), "The label rendered nothing")
    let last = try #require(columns.max())
    return CGFloat(last - first + 1) / renderScale
  }

  // MARK: - Rendering

  private static let renderScale: CGFloat = 2

  private static func alphaRows(of view: some View) throws -> [[UInt8]] {
    let renderer = ImageRenderer(content: view.environment(\.dynamicTypeSize, .accessibility1))
    renderer.scale = renderScale
    let image = try #require(renderer.cgImage)
    var alpha = [UInt8](repeating: 0, count: image.width * image.height)
    let drawn = alpha.withUnsafeMutableBytes { bytes in
      guard
        let context = unsafe CGContext(
          data: bytes.baseAddress,
          width: image.width,
          height: image.height,
          bitsPerComponent: 8,
          bytesPerRow: image.width,
          space: nil,
          bitmapInfo: CGBitmapInfo(alpha: .alphaOnly)
        )
      else { return false }
      context.draw(
        image,
        in: CGRect(x: 0, y: 0, width: image.width, height: image.height)
      )
      return true
    }
    try #require(drawn, "Couldn't read the rendered view")

    return (0..<image.height)
      .map { row in
        Array(alpha[row * image.width..<(row + 1) * image.width])
      }
  }

  private static func descendants(of view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap(descendants)
  }
}
