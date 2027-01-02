// Copyright Justin Bishop, 2026

import FactoryKit
import PodHavenData
import PodHavenKitTesting
import SwiftUI
import Testing
import UIKit
import UIKit.UIGestureRecognizerSubclass

@testable import PodHaven

@Suite("of keyboard safety tests", .container, .timeLimit(.minutes(5)))
@MainActor struct KeyboardSafetyTests {
  private struct Presenter: View {
    @Bindable var alert: PodHavenData.Alert
    @Bindable var sheet: PodHavenData.Sheet

    var body: some View {
      Color.clear
        .customAlert($alert.config, isEnabled: sheet.config == nil)
        .customSheet($sheet.config, alert: $alert.config)
    }
  }

  @Observable final class PopoverState {
    var isShowing = false
  }

  private struct SpeedPopover: View {
    @Bindable var state: PopoverState

    var body: some View {
      PlaybackSpeedButton(
        rate: .constant(1),
        isShowingPopover: $state.isShowing,
        containerWidth: 300
      )
    }
  }

  // What `screens` counted each time the app ended editing.
  @MainActor private final class EndedEditing {
    private(set) var screenCounts: [Int] = []

    init(screens: @escaping () -> Int) throws {
      let application = try #require(Container.shared.uiApplication() as? FakeApplication)
      application.onEndEditing = { [weak self] in self?.screenCounts.append(screens()) }
    }
  }

  @Test("editing ends before a sheet opens, and before an alert opens over it")
  func sheetAndItsAlert() async throws {
    let alert = Container.shared.alert()
    let sheet = Container.shared.sheet()
    let host = TestHostingController(rootView: Presenter(alert: alert, sheet: sheet))
    try await withHostedTestWindow(host) { _ in
      let endedEditing = try EndedEditing { Self.presentedCount(over: host) }

      sheet(id: "probe") { Text("sheet") }
      try await Self.waitForPresented(1, over: host)
      #expect(endedEditing.screenCounts == [0])

      alert("over the sheet")
      try await Self.waitForPresented(2, over: host)
      #expect(endedEditing.screenCounts == [0, 1])

      alert.config = nil
      try await Self.waitForPresented(1, over: host)
      sheet.dismiss()
      try await Self.waitForPresented(0, over: host)
      #expect(endedEditing.screenCounts == [0, 1], "Closing them ended editing")
    }
  }

  @Test("editing ends before an alert opens")
  func alert() async throws {
    let alert = Container.shared.alert()
    let host = TestHostingController(
      rootView: Presenter(alert: alert, sheet: Container.shared.sheet())
    )
    try await withHostedTestWindow(host) { _ in
      let endedEditing = try EndedEditing { Self.presentedCount(over: host) }

      alert("over the root")
      try await Self.waitForPresented(1, over: host)
      #expect(endedEditing.screenCounts == [0])

      alert.config = nil
      try await Self.waitForPresented(0, over: host)
    }
  }

  @Test("editing ends before a popover opens")
  func popover() async throws {
    let state = PopoverState()
    let host = TestHostingController(rootView: SpeedPopover(state: state))
    try await withHostedTestWindow(host) { _ in
      let endedEditing = try EndedEditing { Self.presentedCount(over: host) }

      state.isShowing = true
      try await Self.waitForPresented(1, over: host)
      #expect(endedEditing.screenCounts == [0])

      state.isShowing = false
      try await Self.waitForPresented(0, over: host)
    }
  }

  @Test("editing ends before the database share sheet opens")
  func databaseShareSheet() async throws {
    let viewModel = Container.shared.databaseExportViewModel()
    let host = TestHostingController(rootView: Color.clear.modifier(DatabaseExportPresenter()))
    try await withHostedTestWindow(host) { _ in
      let endedEditing = try EndedEditing { Self.presentedCount(over: host) }

      await viewModel.startSharing()
      try await Self.waitForPresented(1, over: host)
      #expect(endedEditing.screenCounts == [0])

      viewModel.sharedSnapshot = nil
      try await Self.waitForPresented(0, over: host)
    }
  }

  @Test("editing ends before the database file mover opens")
  func databaseFileMover() async throws {
    let viewModel = Container.shared.databaseExportViewModel()
    let host = TestHostingController(rootView: Color.clear.modifier(DatabaseExportPresenter()))
    try await withHostedTestWindow(host) { _ in
      // Cancelling the export as editing ends keeps the system's file browser from opening.
      let endedEditing = try EndedEditing {
        viewModel.isExporting = false
        return Self.presentedCount(over: host)
      }

      viewModel.isExporting = true
      Self.layOut(host)
      #expect(endedEditing.screenCounts == [0])
    }
  }

  @Test("editing ends before a new screen is pushed, and a pop keeps it")
  func navigation() async throws {
    let manager = Container.shared.navigation().settings
    let host = TestHostingController(rootView: NavStack(manager: manager) { Color.clear })
    try await withHostedTestWindow(host) { _ in
      let stack = try #require(Self.navigationController(in: host))
      let endedEditing = try EndedEditing { stack.viewControllers.count }

      manager.path = [.settingsSection(.opml)]
      try await Self.waitForScreens(2, in: stack, of: host)
      #expect(endedEditing.screenCounts == [1])

      manager.path.append(.settingsSection(.swipeActions))
      try await Self.waitForScreens(3, in: stack, of: host)
      #expect(endedEditing.screenCounts == [1, 2])

      manager.path.removeLast()
      try await Self.waitForScreens(2, in: stack, of: host)
      #expect(endedEditing.screenCounts == [1, 2], "The pop ended editing")

      manager.path = [.settingsSection(.swipeActions)]
      Self.layOut(host)
      #expect(endedEditing.screenCounts == [1, 2, 2], "A replaced screen kept editing")

      manager.path = []
      try await Self.waitForScreens(1, in: stack, of: host)
      #expect(endedEditing.screenCounts == [1, 2, 2], "The pop to the root ended editing")
    }
  }

  @Test("a screen pushed from code shows even when ending editing updates the view")
  func pushThroughAnUpdate() async throws {
    let manager = Container.shared.navigation().settings
    let host = TestHostingController(rootView: NavStack(manager: manager) { Color.clear })
    try await withHostedTestWindow(host) { _ in
      let application = try #require(Container.shared.uiApplication() as? FakeApplication)
      let stack = try #require(Self.navigationController(in: host))
      application.onEndEditing = { Self.layOut(host) }

      manager.path = [.settingsSection(.opml)]
      try await Self.waitForScreens(2, in: stack, of: host)

      manager.path.append(.settingsSection(.swipeActions))
      try await Self.waitForScreens(3, in: stack, of: host)
    }
  }

  @Test("editing ends before a form pushes the icon picker")
  func iconPicker() async throws {
    let host = TestHostingController(
      rootView: IconPickerStack(icon: .constant(.tag)) {
        Form { IconPickerLink(icon: .tag) }
      }
    )
    try await withHostedTestWindow(host) { _ in
      let stack = try #require(Self.navigationController(in: host))
      let endedEditing = try EndedEditing { stack.viewControllers.count }

      let form = try #require(Self.descendant(UICollectionView.self, of: host.view))
      form.selectItem(at: [0, 0], animated: false, scrollPosition: [])
      form.delegate?.collectionView?(form, didSelectItemAt: [0, 0])
      try await Self.waitForScreens(2, in: stack, of: host)
      #expect(endedEditing.screenCounts == [1])
    }
  }

  @Test("a first-appearance action doesn't run again once a pushed screen pops")
  func firstAppearance() async throws {
    let manager = Container.shared.navigation().settings
    let appeared = AsyncLatch<Void>()
    let covered = AsyncLatch<Void>()
    let reappeared = AsyncLatch<Void>()
    var firstAppearances = 0
    let host = TestHostingController(
      rootView: NavStack(manager: manager) {
        Color.clear
          .onFirstAppear { firstAppearances += 1 }
          .onAppear { covered.isOpen ? reappeared.open() : appeared.open() }
          .onDisappear { covered.open() }
      }
    )
    try await withHostedTestWindow(host) { _ in
      try await appeared.wait()
      #expect(firstAppearances == 1)

      manager.path = [.settingsSection(.opml)]
      Self.layOut(host)
      try await covered.wait()

      manager.path = []
      Self.layOut(host)
      try await reappeared.wait()
      #expect(firstAppearances == 1)
    }
  }

  // SwiftUI attaches a row's recognizer only as a real touch reaches the row, so these drive one.
  @Test(
    "editing ends when the keyboard hides during a touch, or just after it",
    arguments: [false, true]
  )
  func contextMenu(lifted: Bool) async throws {
    let application = try #require(Container.shared.uiApplication() as? FakeApplication)
    let endedEditing = AsyncLatch<Void>()
    application.onEndEditing = { endedEditing.open() }
    let recognizer = MenuTouchRecognizer()

    recognizer.touchesBegan([], with: UIEvent())
    if lifted {
      recognizer.touchesEnded([], with: UIEvent())
      recognizer.reset()
    }
    #expect(!endedEditing.isOpen)

    Self.hideKeyboard()
    try await endedEditing.wait()
  }

  @Test("a keyboard that hides well after a touch keeps editing")
  func touchLongOver() async throws {
    let notifier = Container.shared.notifier()
    let sleeper = try #require(Container.shared.sleeper() as? FakeSleeper)
    let recognizer = MenuTouchRecognizer()

    recognizer.touchesBegan([], with: UIEvent())
    recognizer.touchesEnded([], with: UIEvent())
    recognizer.reset()
    #expect(notifier.streamCount(for: UIResponder.keyboardWillHideNotification) == 1)

    try await sleeper.awaitSleepRequests()
    await sleeper.advanceTime(by: MenuTouchRecognizer.menuDelay)
    try await Wait.until(
      { notifier.streamCount(for: UIResponder.keyboardWillHideNotification) == 0 },
      { "The touch still watches the keyboard" }
    )
  }

  // MARK: - Helpers

  private static func hideKeyboard() {
    let name = UIResponder.keyboardWillHideNotification
    Container.shared.notifier().continuation(for: name).yield(Notification(name: name))
  }

  // Updates the view inside the test's dependency context, which a later run-loop turn lacks.
  private static func layOut(_ host: UIViewController) {
    host.view.setNeedsLayout()
    host.view.layoutIfNeeded()
  }

  private static func presentedCount(over host: UIViewController) -> Int {
    sequence(first: host, next: \.presentedViewController).reduce(-1) { count, _ in count + 1 }
  }

  private static func waitForPresented(_ count: Int, over host: UIViewController) async throws {
    for controller in sequence(first: host, next: \.presentedViewController) { layOut(controller) }
    try await Wait.until(
      { @MainActor in
        presentedCount(over: host) == count
          && sequence(first: host, next: \.presentedViewController)
            .allSatisfy { !$0.isBeingPresented && !$0.isBeingDismissed }
      },
      { @MainActor in "\(presentedCount(over: host)) presented, not \(count)" }
    )
  }

  private static func waitForScreens(
    _ count: Int,
    in stack: UINavigationController,
    of host: UIViewController
  ) async throws {
    layOut(host)
    try await Wait.until(
      { @MainActor in stack.viewControllers.count == count },
      { @MainActor in "\(stack.viewControllers.count) screens, not \(count)" }
    )
  }

  private static func descendant<V: UIView>(_ type: V.Type, of view: UIView) -> V? {
    if let match = view as? V { return match }
    for subview in view.subviews {
      if let match = descendant(type, of: subview) { return match }
    }
    return nil
  }

  private static func navigationController(
    in controller: UIViewController
  ) -> UINavigationController? {
    if let stack = controller as? UINavigationController { return stack }
    for child in controller.children {
      if let stack = navigationController(in: child) { return stack }
    }
    return nil
  }
}
