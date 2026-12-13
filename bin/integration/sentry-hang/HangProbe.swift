// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Logging
import Sentry
import SwiftUI
import UIKit

private final class ProbeFileManager: FileManager, @unchecked Sendable {
  override func containerURL(forSecurityApplicationGroupIdentifier groupIdentifier: String) -> URL?
  {
    URL.documentsDirectory.appendingPathComponent("widget", isDirectory: true)
  }
}

private struct ProbeStore: KeyValueStore {
  let delay: TimeInterval
  let started: @Sendable () -> Void
  var allKeys: [String] { UserDefaults.standard.allKeys }
  func data(forKey key: String) -> Data? { UserDefaults.standard.data(forKey: key) }
  func string(forKey key: String) -> String? { UserDefaults.standard.string(forKey: key) }
  func removeObject(forKey key: String) { UserDefaults.standard.removeObject(forKey: key) }
  func set(_ value: Any?, forKey key: String) {
    started()
    Thread.sleep(forTimeInterval: delay)
    UserDefaults.standard.set(value, forKey: key)
  }
}

private struct PhoneScenePhaseReporter: ViewModifier {
  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    content.onChange(of: scenePhase, initial: true) { _, phase in
      let activation = Container.shared.processActivationDiagnostics()
      activation.recordLaunch(
        applicationState: UIApplication.shared.applicationState,
        prewarmed: false
      )
      if phase == .active { activation.record(.activated) }
      Container.shared.appHangReportingGate().handleScenePhaseChange(to: phase)
    }
  }
}

// A bounded layout feedback loop: each layout of the container flips the safe area of the
// stack's navigation controller and dirties the container again, so one layout pass cycles the
// NavStack root's geometry.
private final class SafeAreaFlippingController: UIViewController {
  private let child = UIHostingController(
    rootView: NavStack(manager: Navigation.PathManager()) { Color.clear }
  )
  private var remainingFlips = 0
  private var finished: () -> Void = {}

  override func viewDidLoad() {
    super.viewDidLoad()
    addChild(child)
    view.addSubview(child.view)
    child.view.frame = view.bounds
    child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    child.didMove(toParent: self)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    guard remainingFlips > 0 else { return }
    remainingFlips -= 1
    if remainingFlips == 0 {
      finished()
      finished = {}
    }
    let target = Self.navigationController(in: child) ?? child
    target.additionalSafeAreaInsets.top = target.additionalSafeAreaInsets.top == 0 ? 50 : 0
    view.setNeedsLayout()
  }

  private static func navigationController(in controller: UIViewController) -> UIViewController? {
    if controller is UINavigationController { return controller }
    for child in controller.children {
      if let found = navigationController(in: child) { return found }
    }
    return nil
  }

  func flipSafeArea(times: Int, then finished: @escaping () -> Void) {
    remainingFlips = times
    self.finished = finished
    view.setNeedsLayout()
  }
}

@MainActor private final class LayoutLoopHolder {
  var controller: SafeAreaFlippingController?
}

private struct LayoutLoopStack: UIViewControllerRepresentable {
  let holder: LayoutLoopHolder

  func makeUIViewController(context: Context) -> SafeAreaFlippingController {
    let controller = SafeAreaFlippingController()
    holder.controller = controller
    return controller
  }

  func updateUIViewController(_ controller: SafeAreaFlippingController, context: Context) {}
}

@main
struct HangProbe: App {
  nonisolated private static let log = Log.as(LogSubsystem.App.main)
  // The hang outlasts the Sentry log batch's flush timeout and its delivery, and the background
  // write outlasts the hang, so it is still pending when the recovered event is captured.
  nonisolated private static let foregroundHangSeconds: TimeInterval = 20
  nonisolated private static let backgroundWriteSeconds: TimeInterval = 45
  private let run = ProcessInfo.processInfo.environment["PODHAVEN_HANG_RUN"] ?? UUID().uuidString
  private let layoutLoop = LayoutLoopHolder()

  init() {
    Container.shared.fileManager.register { ProbeFileManager() }
    Container.shared.siriCatalogFile.register {
      SiriCatalogFile(url: URL.documentsDirectory.appendingPathComponent("siri-media.json"))
    }
    AppInfo.initializeEnvironment()
    do {
      try FileManager.default.createDirectory(
        at: WidgetInfo.recentLogFileURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
    } catch {
      fatalError("Unable to prepare controlled widget directory: \(error)")
    }
    LoggingSystem.bootstrap { label in
      MultiplexLogHandler([
        FileLogHandler(
          label: label,
          fileURL: AppInfo.recentLogFileURL,
          maxFileSizeBytes: AppInfo.recentLogMaxFileSizeBytes,
          targetFileSizeBytes: AppInfo.recentLogTargetFileSizeBytes,
          historyPolicy: .preservePreviousSession,
          writeSynchronously: { _ in false }
        ),
        SentryLogHandler(label: label),
      ])
    }
    let widget = FileLogHandler(
      label: "PodHaven/ControlledWidgetProbe",
      fileURL: WidgetInfo.recentLogFileURL,
      maxFileSizeBytes: WidgetInfo.recentLogMaxFileSizeBytes,
      targetFileSizeBytes: WidgetInfo.recentLogTargetFileSizeBytes,
      historyPolicy: .preservePreviousSession,
      writeSynchronously: { _ in false }
    )
    widget.log(
      event: LogEvent(
        level: .debug,
        message: "controlled widget ready",
        metadata: nil,
        source: "ControlledHangProbe",
        file: #fileID,
        function: #function,
        line: #line
      )
    )
    Self.log.debug("controlled session ready run=\(run)")
    let options = Sentry.Options()
    AppLauncher.configureSentryOptions(options)
    options.environment = "diagnostics-issue-644"
    options.sendDefaultPii = false
    options.enableAutoSessionTracking = false
    options.enableMetricKit = false
    let run = run
    let beforeSendLog = options.beforeSendLog
    options.beforeSendLog = { log in
      guard let log = beforeSendLog?(log) else { return nil }
      log.setAttribute(
        SentryLog.Attribute(string: "diagnostics-issue-644"),
        forKey: "sentry.environment"
      )
      log.setAttribute(SentryLog.Attribute(string: run), forKey: "diagnostic-run")
      return log
    }
    let initialScope = options.initialScope
    options.initialScope = { scope in
      let scope = initialScope(scope)
      scope.setTag(value: run, key: "diagnostic-run")
      scope.setUser(nil)
      return scope
    }
    SentrySDK.start(options: options)
    Container.shared.appHangReportingGate().start()
  }

  var body: some Scene {
    WindowGroup {
      LayoutLoopStack(holder: layoutLoop)
        .overlay { Text("Controlled recovered-hang diagnostics") }
        .modifier(PhoneScenePhaseReporter())
        .onAppear {
          DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            Container.shared.processActivationDiagnostics().record(.contentAppeared)
            Container.shared.navigation().currentTab = .settings
            layoutLoop.controller?
              .flipSafeArea(times: 40) {
                Container.shared.podcastDetailPerformanceDiagnostics()
                  .measure(.filterRefresh, episodeCount: 12) {}
                DispatchQueue.global()
                  .async {
                    true
                      .store(
                        to: ProbeStore(delay: Self.backgroundWriteSeconds) {
                          DispatchQueue.main.async {
                            true
                              .store(
                                to: ProbeStore(delay: Self.foregroundHangSeconds) {
                                  Self.log.debug("controlled hang starting")
                                },
                                forKey: "controlled-foreground"
                              )
                            Self.log.debug("controlled hang recovered")
                          }
                        },
                        forKey: "controlled-background"
                      )
                  }
              }
          }
        }
    }
  }
}
