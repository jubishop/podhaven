// Copyright Justin Bishop, 2026

import FactoryKit
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("of Sheet alert presentation tests", .container)
@MainActor final class SheetAlertPresentationTests {
  @Observable final class ProbeState {
    var appearedSheets: [String] = []
    var disappearedSheets: [String] = []
    var showsPresenter = true
  }

  private struct ProbeRoot<Root: View>: View {
    @Bindable var alert: PodHaven.Alert
    @Bindable var sheet: PodHaven.Sheet
    @Bindable var state: ProbeState
    let root: Root

    var body: some View {
      if state.showsPresenter {
        root
          .customAlert($alert.config, isEnabled: sheet.config == nil)
          .customSheet($sheet.config, alert: $alert.config)
      } else {
        Text("removed")
      }
    }
  }

  // A window from an earlier scenario can outlive it, and its presenter still presents and clears
  // the configs of the Alert and Sheet it is bound to, so each scenario resolves its own.
  private func makeAlertAndSheet() -> (PodHaven.Alert, PodHaven.Sheet) {
    Container.shared.alert.reset(.scope)
    Container.shared.sheet.reset(.scope)
    return (Container.shared.alert(), Container.shared.sheet())
  }

  private func makeWindow(
    alert: PodHaven.Alert,
    sheet: PodHaven.Sheet,
    state: ProbeState,
    root: some View = Text("probe root")
  ) async throws -> UIWindow {
    let host = UIHostingController(
      rootView: ProbeRoot(alert: alert, sheet: sheet, state: state, root: root)
    )
    let scene = try #require(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    )
    try await keepTestSceneOnScreen(scene)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    window.rootViewController = host
    window.makeKeyAndVisible()
    host.view.layoutIfNeeded()
    return window
  }

  private static func alertController(in window: UIWindow) -> UIAlertController? {
    var vc = window.rootViewController
    while let presented = vc?.presentedViewController {
      if let alertVC = presented as? UIAlertController { return alertVC }
      vc = presented
    }
    return nil
  }

  private func cleanUpImmediately(_ window: UIWindow) {
    window.rootViewController?.dismiss(animated: false)
    window.isHidden = true
  }

  private func cleanUp(_ window: UIWindow) async throws {
    window.rootViewController?.dismiss(animated: false)
    try await Wait.until(
      maxAttempts: 400,
      { @MainActor in
        window.rootViewController?.presentedViewController == nil
          && Self.alertController(in: window) == nil
      },
      { @MainActor in "window still had presented content during cleanup" }
    )
    window.isHidden = true
  }

  @Test("custom sheet and alert presentation paths")
  func customSheetPresentation() async throws {
    try await rootAlertPresentsActionsAndDismisses()
    try await alertOverSheetPresents()
    try await alertOverOPMLImportSheetPresents()
    try await alertOverPodcastSettingsPresents()
    try await alertOverManualFeedEntryPresents()
    try await sheetDismissalClearsPresentation()
    try await externalSheetDismissalClearsPresentation()
    try await staleSheetConfigClearsWhenPresenterDisappears()
    try await olderSheetDisappearDoesNotClearNewerConfig(waitForPresentation: false)
    try await olderSheetDisappearDoesNotClearNewerConfig(waitForPresentation: true)
  }

  private func rootAlertPresentsActionsAndDismisses() async throws {
    let (alert, sheet) = makeAlertAndSheet()
    let window = try await makeWindow(alert: alert, sheet: sheet, state: ProbeState())
    defer { cleanUpImmediately(window) }

    alert(title: "Root Probe", "root message") {
      Button("Delete", role: .destructive) {}
      Button("Cancel", role: .cancel) {}
    }

    let alertController = try await Wait.forValue(maxAttempts: 400) { @MainActor in
      Self.alertController(in: window)
    }
    #expect(alertController.title == "Root Probe")
    #expect(alertController.message == "root message")
    #expect(alertController.actions.contains { $0.title == "Delete" && $0.style == .destructive })
    #expect(alertController.actions.contains { $0.title == "Cancel" && $0.style == .cancel })

    alert.config = nil
    try await Wait.until(
      maxAttempts: 400,
      { @MainActor in Self.alertController(in: window) == nil },
      { @MainActor in "root alert never dismissed" }
    )
    try await cleanUp(window)
  }

  private func alertOverSheetPresents() async throws {
    let (alert, sheet) = makeAlertAndSheet()
    let window = try await makeWindow(alert: alert, sheet: sheet, state: ProbeState())
    defer { cleanUpImmediately(window) }

    sheet(id: "probe") { Text("sheet content") }
    try await Wait.until(
      maxAttempts: 400,
      { @MainActor in window.rootViewController?.presentedViewController != nil },
      { @MainActor in "sheet never presented" }
    )

    alert(title: "Probe", "experiment message") {
      Button("Delete", role: .destructive) {}
      Button("Cancel", role: .cancel) {}
    }

    try await Wait.until(
      maxAttempts: 400,
      { @MainActor in Self.alertController(in: window) != nil },
      { @MainActor in "alert never presented over the sheet" }
    )

    alert.config = nil
    sheet.config = nil
    try await cleanUp(window)
  }

  private func alertOverOPMLImportSheetPresents() async throws {
    let url = URL(string: "file:///sheet-alert.opml")!
    let fakeFileManager = try #require(Container.shared.fileManager() as? FakeFileManager)
    try await fakeFileManager.writeData(PreviewBundle.loadAsset(named: "small", in: .OPML), to: url)

    try await alertPresentsOverAppSheet("the OPML import sheet", root: OPMLView()) {
      await Container.shared.opmlViewModel().importOPMLFromURL(url: url)
    }
  }

  private func alertOverPodcastSettingsPresents() async throws {
    let podcast = try await Create.podcast()
    let viewModel = PodcastDetailViewModel(podcast: DisplayedPodcast(podcast))

    try await alertPresentsOverAppSheet("Podcast Settings") { viewModel.showSettings() }
  }

  private func alertOverManualFeedEntryPresents() async throws {
    let viewModel = SearchViewModel()

    try await alertPresentsOverAppSheet("Manual Feed Entry") { viewModel.showManualFeedEntry() }
  }

  private func alertPresentsOverAppSheet(
    _ name: String,
    root: some View = Text("probe root"),
    present: () async throws -> Void
  ) async throws {
    let (alert, sheet) = makeAlertAndSheet()
    let window = try await makeWindow(alert: alert, sheet: sheet, state: ProbeState(), root: root)
    defer { cleanUpImmediately(window) }

    try await present()
    try await Wait.until(
      maxAttempts: 400,
      { @MainActor in window.rootViewController?.presentedViewController != nil },
      { @MainActor in "\(name) never presented" }
    )

    alert(title: "Probe", "raised over \(name)")

    try await Wait.until(
      maxAttempts: 400,
      { @MainActor in Self.alertController(in: window) != nil },
      { @MainActor in "alert never presented over \(name)" }
    )

    alert.config = nil
    sheet.config = nil
    try await cleanUp(window)
  }

  private func sheetDismissalClearsPresentation() async throws {
    let (alert, sheet) = makeAlertAndSheet()
    let window = try await makeWindow(alert: alert, sheet: sheet, state: ProbeState())
    defer { cleanUpImmediately(window) }

    sheet(id: "probe") { Text("sheet content") }
    try await Wait.until(
      maxAttempts: 400,
      { @MainActor in window.rootViewController?.presentedViewController != nil },
      { @MainActor in "sheet never presented" }
    )

    sheet.dismiss()

    try await Wait.until(
      maxAttempts: 400,
      { @MainActor in window.rootViewController?.presentedViewController == nil },
      { @MainActor in "sheet never dismissed" }
    )
    #expect(sheet.config == nil)
    try await cleanUp(window)
  }

  private func externalSheetDismissalClearsPresentation() async throws {
    let (alert, sheet) = makeAlertAndSheet()
    let window = try await makeWindow(alert: alert, sheet: sheet, state: ProbeState())
    defer { cleanUpImmediately(window) }

    sheet(id: "probe") { Text("sheet content") }
    let presented = try await Wait.forValue(maxAttempts: 400) { @MainActor in
      window.rootViewController?.presentedViewController
    }

    presented.dismiss(animated: false)

    try await Wait.until(
      maxAttempts: 400,
      { @MainActor in window.rootViewController?.presentedViewController == nil },
      { @MainActor in "sheet never dismissed externally" }
    )
    try await Wait.until(
      maxAttempts: 400,
      { @MainActor in sheet.config == nil },
      { @MainActor in "external sheet dismissal did not clear config" }
    )
    try await cleanUp(window)
  }

  private func staleSheetConfigClearsWhenPresenterDisappears() async throws {
    let (alert, sheet) = makeAlertAndSheet()
    let state = ProbeState()
    let window = try await makeWindow(alert: alert, sheet: sheet, state: state)
    defer { cleanUpImmediately(window) }

    sheet(id: "probe") { Text("sheet content") }
    try await Wait.until(
      maxAttempts: 400,
      { @MainActor in window.rootViewController?.presentedViewController != nil },
      { @MainActor in "sheet never presented" }
    )
    #expect(sheet.config != nil)

    state.showsPresenter = false

    try await Wait.until(
      maxAttempts: 400,
      { @MainActor in sheet.config == nil },
      { @MainActor in "stale sheet config was not cleared after presenter disappeared" }
    )
    try await cleanUp(window)
  }

  private func olderSheetDisappearDoesNotClearNewerConfig(waitForPresentation: Bool) async throws {
    let (alert, sheet) = makeAlertAndSheet()
    let state = ProbeState()
    let window = try await makeWindow(alert: alert, sheet: sheet, state: state)
    defer { cleanUpImmediately(window) }

    sheet(id: "first") {
      Text("first sheet")
        .onAppear { state.appearedSheets.append("first") }
        .onDisappear { state.disappearedSheets.append("first") }
    }
    try await Wait.until(
      maxAttempts: 400,
      { @MainActor in window.rootViewController?.presentedViewController != nil },
      { @MainActor in "first sheet never presented" }
    )
    let firstConfig = try #require(sheet.config)

    if waitForPresentation {
      try await Wait.until(
        maxAttempts: 400,
        { @MainActor in
          guard let presented = window.rootViewController?.presentedViewController else {
            return false
          }
          return state.appearedSheets.contains("first")
            && !presented.isBeingPresented
            && presented.transitionCoordinator == nil
        },
        { @MainActor in "first sheet presentation never completed" }
      )
    }

    sheet(id: "second") {
      Text("second sheet")
        .onAppear { state.appearedSheets.append("second") }
    }
    let secondConfig = try #require(sheet.config)
    #expect(secondConfig.id != firstConfig.id)
    #expect(secondConfig.userID == AnyHashable("second"))

    try await Wait.until(
      maxAttempts: 400,
      { @MainActor in
        state.disappearedSheets.contains("first") && state.appearedSheets.contains("second")
      },
      { @MainActor in "first sheet was not replaced by the second sheet" }
    )

    #expect(sheet.config?.id == secondConfig.id)
    #expect(sheet.config?.userID == AnyHashable("second"))

    sheet.config = nil
    try await cleanUp(window)
  }
}
