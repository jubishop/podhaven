// Copyright Justin Bishop, 2026

import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("of SettingsRow layout tests", .container)
@MainActor struct SettingsRowLayoutTests {
  private enum RowContent: CaseIterable, CustomStringConvertible {
    case label
    case labelAndValue
    case toggle
    case stackedToggle

    var description: String {
      switch self {
      case .label: "a label"
      case .labelAndValue: "a label and value"
      case .toggle: "a toggle"
      case .stackedToggle: "a stacked toggle"
      }
    }
  }

  private struct Fixture: View {
    let content: RowContent

    var body: some View {
      Form {
        SettingsRow(infoText: "Help") {
          switch content {
          case .label:
            Text("Next Track Behavior")
            Spacer()
          case .labelAndValue:
            HStack {
              Text("Default Playback Rate")
              Spacer()
              Text("1.0×")
                .foregroundStyle(.secondary)
            }
          case .toggle:
            Toggle("Show Time Remaining", isOn: .constant(true))
          case .stackedToggle:
            Toggle("Command Center Scrubbing", isOn: .constant(true))
              .toggleStyle(.stacked)
          }
        }
      }
    }
  }

  @Test("settings row labels wrap rather than truncate in a narrow row")
  func settingsRowLabelsWrapInANarrowRow() async throws {
    for content in RowContent.allCases {
      let wide = try await Self.rowHeight(of: content, width: 390)
      let narrow = try await Self.rowHeight(of: content, width: 200)
      #expect(
        narrow > wide,
        "The settings row with \(content) kept its \(wide)-point height when narrowed"
      )
    }
  }

  private static func rowHeight(of content: RowContent, width: CGFloat) async throws -> CGFloat {
    let host = TestHostingController(rootView: Fixture(content: content))
    return try await withHostedTestWindow(host, size: CGSize(width: width, height: 800)) { _ in
      host.view.setNeedsLayout()
      host.view.layoutIfNeeded()
      let rows = descendants(of: host.view).compactMap { $0 as? UICollectionViewCell }
      try #require(rows.count == 1, "Found \(rows.count) rows for \(content)")
      return try #require(rows.first).bounds.height
    }
  }

  private static func descendants(of view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap(descendants)
  }
}
