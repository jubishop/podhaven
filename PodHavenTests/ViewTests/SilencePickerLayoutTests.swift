// Copyright Justin Bishop, 2026

import FactoryKit
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("of silence picker layout tests", .container)
@MainActor struct SilencePickerLayoutTests {
  private struct PickerLayout: CustomStringConvertible {
    let valueOrigin: CGPoint
    let rowHeight: CGFloat

    var description: String { "value at \(valueOrigin) in a \(rowHeight)-point row" }

    func matches(_ other: PickerLayout) -> Bool {
      abs(valueOrigin.x - other.valueOrigin.x) <= 1
        && abs(valueOrigin.y - other.valueOrigin.y) <= 1
        && abs(rowHeight - other.rowHeight) <= 1
    }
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
    let userSettings = Container.shared.userSettings()

    var silenceLayouts: [PickerLayout] = []
    for mode in [nil] + SilenceMode.allCases {
      let podcast = try await Create.podcast(silenceMode: mode)
      silenceLayouts.append(
        try await Self.pickerLayout(
          of: podcast,
          showing: mode?.title ?? "Use Global (\(userSettings.silenceMode.title))"
        )
      )
    }
    var quietLayouts: [PickerLayout] = []
    for protection in [nil] + QuietAudioProtection.allCases {
      let podcast = try await Create.podcast(quietAudioProtection: protection)
      quietLayouts.append(
        try await Self.pickerLayout(
          of: podcast,
          showing: protection?.title ?? "Use Global (\(userSettings.quietAudioProtection.title))"
        )
      )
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
    for title in [
      "Use Global (\(userSettings.silenceMode.title))",
      "Use Global (\(userSettings.quietAudioProtection.title))",
    ] {
      let wide = try await Self.pickerLayout(of: podcast, showing: title)
      let narrow = try await Self.pickerLayout(of: podcast, showing: title, width: 200)
      #expect(
        narrow.rowHeight > wide.rowHeight,
        "The podcast row showing \(title) kept its height when narrowed: \(narrow)"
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
    showing title: String,
    width: CGFloat = 390
  ) async throws -> PickerLayout {
    let displayed = DisplayedPodcast(podcast)
    let viewModel = PodcastDetailViewModel(podcast: displayed)
    return try await pickerLayout(
      of: PodcastSettingsView(viewModel: viewModel, settings: displayed.settings),
      showing: title,
      width: width
    )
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
      return PickerLayout(
        valueOrigin: value.convert(value.bounds, to: row).origin,
        rowHeight: row.bounds.height
      )
    }
  }

  private static func descendants(of view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap(descendants)
  }
}
