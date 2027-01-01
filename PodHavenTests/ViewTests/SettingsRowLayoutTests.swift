// Copyright Justin Bishop, 2026

import PodHavenKitTesting
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("of SettingsRow layout tests", .container)
@MainActor struct SettingsRowLayoutTests {
  private final class LabelMarkerView: UIView {}
  private final class ValueMarkerView: UIView {}

  private struct LabelMarker: UIViewRepresentable {
    func makeUIView(context: Context) -> LabelMarkerView { LabelMarkerView() }
    func updateUIView(_ uiView: LabelMarkerView, context: Context) {}
  }

  private struct ValueMarker: UIViewRepresentable {
    func makeUIView(context: Context) -> ValueMarkerView { ValueMarkerView() }
    func updateUIView(_ uiView: ValueMarkerView, context: Context) {}
  }

  private enum ControlContent: CaseIterable, CustomStringConvertible {
    case toggle
    case labeledContent

    var description: String {
      switch self {
      case .toggle: "a toggle"
      case .labeledContent: "labeled content"
      }
    }
  }

  private struct ControlLayout: CustomStringConvertible {
    let label: CGRect
    let control: CGRect

    var description: String { "label at \(label), control at \(control)" }
  }

  private struct ControlFixture: View {
    let content: ControlContent
    let size: DynamicTypeSize

    var body: some View {
      Form {
        SettingsRow(infoText: "Help") {
          switch content {
          case .toggle:
            Toggle(isOn: .constant(true)) {
              LabelMarker()
                .frame(width: 80, height: 20)
            }
          case .labeledContent:
            LabeledContent {
              ValueMarker()
                .frame(width: 40, height: 20)
            } label: {
              LabelMarker()
                .frame(width: 80, height: 20)
            }
          }
        }
      }
      .environment(\.dynamicTypeSize, size)
    }
  }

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

  @Test("settings rows put their control under the label at accessibility text sizes")
  func settingsRowsStackAtAccessibilitySizes() async throws {
    for content in ControlContent.allCases {
      for size in [DynamicTypeSize.accessibility1, .accessibility5] {
        let layout = try await Self.controlLayout(of: content, size: size)
        #expect(
          layout.control.minY >= layout.label.maxY,
          "The row with \(content) at \(size) kept its control beside the label: \(layout)"
        )
        #expect(
          abs(layout.control.minX - layout.label.minX) <= 1,
          "The row with \(content) at \(size) didn't align its control with the label: \(layout)"
        )
      }
    }
  }

  @Test("settings rows keep their control beside the label below accessibility text sizes")
  func settingsRowsStaySideBySideBelowAccessibilitySizes() async throws {
    for content in ControlContent.allCases {
      for size in [DynamicTypeSize.large, .xxxLarge] {
        let layout = try await Self.controlLayout(of: content, size: size)
        #expect(
          layout.control.minX >= layout.label.maxX
            && layout.control.minY < layout.label.maxY
            && layout.label.minY < layout.control.maxY,
          "The row with \(content) at \(size) moved its control off the label's line: \(layout)"
        )
      }
    }
  }

  private static func controlLayout(
    of content: ControlContent,
    size: DynamicTypeSize
  ) async throws -> ControlLayout {
    let host = TestHostingController(rootView: ControlFixture(content: content, size: size))
    return try await withHostedTestWindow(host, size: CGSize(width: 390, height: 800)) { window in
      host.view.setNeedsLayout()
      host.view.layoutIfNeeded()
      let views = descendants(of: host.view).filter { !$0.bounds.isEmpty }
      let label = try #require(
        views.filter { $0 is LabelMarkerView }
          .map { $0.convert($0.bounds, to: window) }
          .min { $0.minY < $1.minY },
        "Found no label for \(content)"
      )
      let control = try #require(
        views.first { view in
          switch content {
          case .toggle: view is UISwitch
          case .labeledContent: view is ValueMarkerView
          }
        },
        "Found no control for \(content)"
      )
      return ControlLayout(label: label, control: control.convert(control.bounds, to: window))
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
