// Copyright Justin Bishop, 2026

import FactoryKit
import PodHavenData
import PodHavenKitTesting
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("of silence picker layout tests", .container)
@MainActor struct SilencePickerLayoutTests {
  private struct PickerLayout: CustomStringConvertible {
    let value: CGRect
    let rowHeight: CGFloat

    var description: String { "value at \(value) in a \(rowHeight)-point row" }

    func matches(_ other: PickerLayout) -> Bool {
      abs(value.minX - other.value.minX) <= 1
        && abs(value.minY - other.value.minY) <= 1
        && abs(rowHeight - other.rowHeight) <= 1
    }
  }

  // Podcast Settings opens with its Playback section's silence rows.
  private enum PodcastRow: Int {
    case shortenSilence
    case quietAudioProtection
  }

  @Test("shorten silence help contains exactly two concise paragraphs")
  func help() {
    #expect(
      SilenceSettingsHelp.text == """
        Shortens clear pauses while keeping natural space around speech. Gentle keeps more space, Balanced shortens more, and Aggressive removes the most. Higher playback speeds shorten pauses a little more automatically. Off keeps the original pauses.

        Requires downloaded audio and completed audio analysis. Playback continues normally while analysis is pending. Pauses aren't shortened during CarPlay playback.
        """
    )
  }

  @Test("settings silence pickers keep their layout whatever option is selected")
  func settingsSilencePickersKeepTheirLayout() async throws {
    let userSettings = Container.shared.userSettings()

    var silenceLayouts: [PickerLayout] = []
    for mode in SilenceMode.allCases {
      userSettings.$silenceMode.new(mode)
      silenceLayouts.append(try await Self.pickerLayout(of: SettingsView(), showing: mode.title))
    }
    var quietLayouts: [PickerLayout] = []
    for protection in QuietAudioProtection.allCases {
      userSettings.$quietAudioProtection.new(protection)
      quietLayouts.append(
        try await Self.pickerLayout(of: SettingsView(), showing: protection.title)
      )
    }

    Self.expectSameLayout(silenceLayouts, "Shorten Silence")
    Self.expectSameLayout(quietLayouts, "Quiet Audio Protection")
  }

  @Test("podcast silence pickers keep their layout whatever option is selected")
  func podcastSilencePickersKeepTheirLayout() async throws {
    var silenceLayouts: [PickerLayout] = []
    for mode in [nil] + SilenceMode.allCases {
      let podcast = try await Create.podcast(silenceMode: mode)
      silenceLayouts.append(try await Self.pickerLayout(of: podcast, row: .shortenSilence))
    }
    var quietLayouts: [PickerLayout] = []
    for protection in [nil] + QuietAudioProtection.allCases {
      let podcast = try await Create.podcast(quietAudioProtection: protection)
      quietLayouts.append(try await Self.pickerLayout(of: podcast, row: .quietAudioProtection))
    }

    Self.expectSameLayout(silenceLayouts, "Shorten Silence")
    Self.expectSameLayout(quietLayouts, "Quiet Audio Protection")
  }

  @Test("silence picker labels wrap rather than truncate in a narrow row")
  func silencePickerLabelsWrapInANarrowRow() async throws {
    let userSettings = Container.shared.userSettings()
    let podcast = try await Create.podcast()

    for title in [userSettings.silenceMode.title, userSettings.quietAudioProtection.title] {
      let wide = try await Self.pickerLayout(of: SettingsView(), showing: title)
      let narrow = try await Self.pickerLayout(of: SettingsView(), showing: title, width: 200)
      #expect(
        narrow.rowHeight > wide.rowHeight,
        "The settings row showing \(title) kept its height when narrowed: \(narrow)"
      )
    }
    for row in [PodcastRow.shortenSilence, .quietAudioProtection] {
      let wide = try await Self.pickerLayout(of: podcast, row: row)
      let narrow = try await Self.pickerLayout(of: podcast, row: row, width: 200)
      #expect(
        narrow.rowHeight > wide.rowHeight,
        "The podcast \(row) row kept its height when narrowed: \(narrow)"
      )
    }
  }

  @Test("podcast silence picker values wrap rather than truncate in a narrow row")
  func podcastSilencePickerValuesWrapInANarrowRow() async throws {
    let userSettings = Container.shared.userSettings()
    userSettings.$silenceMode.new(.aggressive)
    userSettings.$quietAudioProtection.new(.medium)
    let podcast = try await Create.podcast()

    for row in [PodcastRow.shortenSilence, .quietAudioProtection] {
      let wide = try await Self.pickerLayout(of: podcast, row: row)
      let narrow = try await Self.pickerLayout(of: podcast, row: row, width: 200)
      #expect(
        narrow.value.height > wide.value.height,
        "The podcast \(row) value kept its \(wide.value.height)-point height when narrowed"
      )
    }
  }

  private static func expectSameLayout(_ layouts: [PickerLayout], _ row: String) {
    guard let first = layouts.first else {
      Issue.record("\(row) has no layouts")
      return
    }
    #expect(
      layouts.allSatisfy { $0.matches(first) },
      "\(row) moved between options: \(layouts)"
    )
  }

  private static func pickerLayout(
    of podcast: Podcast,
    row: PodcastRow,
    width: CGFloat = 390
  ) async throws -> PickerLayout {
    let displayed = DisplayedPodcast(podcast)
    let viewModel = PodcastDetailViewModel(podcast: displayed)
    let host = TestHostingController(
      rootView: PodcastSettingsView(viewModel: viewModel, settings: displayed.settings)
    )
    return try await withHostedTestWindow(host, size: CGSize(width: width, height: 2400)) { _ in
      host.view.setNeedsLayout()
      host.view.layoutIfNeeded()
      let form = try #require(
        descendants(of: host.view).compactMap { $0 as? UICollectionView }.first
      )
      let cell = try #require(form.cellForItem(at: IndexPath(item: row.rawValue, section: 0)))
      // The picker sits under the label and its help button.
      let value = try #require(
        descendants(of: cell).compactMap { $0 as? UIButton }
          .max { $0.convert($0.bounds, to: cell).minY < $1.convert($1.bounds, to: cell).minY },
        "No picker in the podcast \(row) row"
      )
      return PickerLayout(
        value: value.convert(value.bounds, to: cell),
        rowHeight: cell.bounds.height
      )
    }
  }

  private static func pickerLayout(
    of view: some View,
    showing title: String,
    width: CGFloat = 390
  ) async throws -> PickerLayout {
    let host = TestHostingController(rootView: view)
    return try await withHostedTestWindow(host, size: CGSize(width: width, height: 2400)) { _ in
      host.view.setNeedsLayout()
      host.view.layoutIfNeeded()
      let value = try #require(
        descendants(of: host.view).compactMap { $0 as? UIButton }
          .first { button in
            descendants(of: button).contains { ($0 as? UILabel)?.text == title }
          },
        "No picker shows \(title)"
      )
      let row = try #require(
        sequence(first: value as UIView, next: \.superview)
          .first { $0 is UICollectionViewCell }
      )
      return PickerLayout(value: value.convert(value.bounds, to: row), rowHeight: row.bounds.height)
    }
  }

  private static func descendants(of view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap(descendants)
  }
}
