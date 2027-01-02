// Copyright Justin Bishop, 2026

import PodHavenData
import PodHavenKitTesting
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("of SmartListEditorView tests", .container)
@MainActor final class SmartListEditorViewTests {
  @Test("removing a group while its section is rendered does not trap")
  func removeGroupWhileRendered() async throws {
    let viewModel = SmartListEditorViewModel(
      mode: .create,
      filter: SmartListFilter(groups: [SmartListFilter.Group(combinator: .any)])
    )
    let host = TestHostingController(rootView: SmartListEditorView(viewModel: viewModel))
    try await withHostedTestWindow(host, size: CGSize(width: 390, height: 844)) { window in
      host.view.layoutIfNeeded()

      let group = try #require(viewModel.groups.first)
      viewModel.removeGroup(group.id)
      host.view.setNeedsLayout()
      host.view.layoutIfNeeded()

      #expect(viewModel.groups.isEmpty)
    }
  }

  @Test("a removed group's text field can end editing")
  func endEditingInRemovedGroup() async throws {
    let viewModel = SmartListEditorViewModel(
      filter: SmartListFilter(groups: [
        SmartListFilter.Group(conditions: [Self.titleCondition("nested")])
      ])
    )

    try await Self.editField("nested", of: viewModel) {
      #expect(viewModel.groups[0].conditions.map(\.text) == ["edited"])
      viewModel.removeGroup(viewModel.groups[0].id)
    }

    #expect(viewModel.groups.isEmpty)
  }

  @Test("a removed nested condition's text field can end editing")
  func endEditingInRemovedNestedCondition() async throws {
    let viewModel = SmartListEditorViewModel(
      filter: SmartListFilter(groups: [
        SmartListFilter.Group(
          conditions: [Self.titleCondition("first"), Self.titleCondition("second")]
        )
      ])
    )

    try await Self.editField("second", of: viewModel) {
      #expect(viewModel.groups[0].conditions.map(\.text) == ["first", "edited"])
      viewModel.groups[0].conditions.removeLast()
    }

    #expect(viewModel.groups[0].conditions.map(\.text) == ["first"])
  }

  @Test("a removed top condition's text field can end editing")
  func endEditingInRemovedTopCondition() async throws {
    let viewModel = SmartListEditorViewModel(
      filter: SmartListFilter(
        conditions: [Self.titleCondition("first"), Self.titleCondition("second")]
      )
    )

    try await Self.editField("second", of: viewModel) {
      #expect(viewModel.topGroup.conditions.map(\.text) == ["first", "edited"])
      viewModel.removeTopCondition(viewModel.topGroup.conditions[1].id)
    }

    #expect(viewModel.topGroup.conditions.map(\.text) == ["first"])
  }

  private static func titleCondition(_ text: String) -> SmartListFilter.Condition {
    .episodeText(.title, .contains, text)
  }

  // Types into the field showing `text`, then ends its editing after `remove` but before SwiftUI
  // updates the view, as UIKit can when the list deletes a focused row after the app returns from
  // the background. It tells the field's delegate directly, so no keyboard has to open.
  private static func editField(
    _ text: String,
    of viewModel: SmartListEditorViewModel,
    remove: @MainActor () -> Void
  ) async throws {
    let host = TestHostingController(rootView: SmartListEditorView(viewModel: viewModel))
    try await withHostedTestWindow(host, size: CGSize(width: 390, height: 1400)) { _ in
      let field = try #require(
        descendants(of: host.view).compactMap { $0 as? UITextField }.first { $0.text == text }
      )
      let delegate = try #require(field.delegate)
      field.text = "edited"
      field.sendActions(for: .editingChanged)
      host.view.layoutIfNeeded()

      remove()
      delegate.textFieldDidEndEditing?(field, reason: .committed)
      host.view.setNeedsLayout()
      host.view.layoutIfNeeded()
    }
  }

  private static func descendants(of view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap(descendants)
  }
}
