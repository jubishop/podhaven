// Copyright Justin Bishop, 2025

import FactoryKit
import Intents
import Logging
import PodHavenData
import PodHavenKit
import SwiftUI
import Tagged
import UIKit
import UserNotifications

// MARK: - AppDelegate

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  @DynamicInjected(\.appLauncher) private var appLauncher
  @DynamicInjected(\.cacheBackgroundDelegate) private var cacheBackgroundDelegate
  @DynamicInjected(\.cacheManagerSession) private var cacheManagerSession
  @DynamicInjected(\.dateProvider) private var dateProvider
  @DynamicInjected(\.notificationService) private var notificationService

  private static let log = Log.as(LogSubsystem.App.appDelegate)

  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    let didFinishLaunchingAt = dateProvider.now
    UNUserNotificationCenter.current().delegate = self
    appLauncher.bootstrap(didFinishLaunchingAt: didFinishLaunchingAt)
    return true
  }

  func applicationWillTerminate(_ application: UIApplication) {
    FileLogHandler.flush()
  }

  func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
    guard intent is INPlayMediaIntent else { return nil }
    Container.shared.siriRequestDiagnostics().siriKitArrived()
    return Container.shared.siriPlayback().handler
  }

  func application(
    _ application: UIApplication,
    handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {
    cacheBackgroundDelegate.store(
      id: URLSessionConfiguration.ID(identifier),
      completion: { @MainActor in completionHandler() }
    )
    let cacheSession = cacheManagerSession
    Task {
      let restoredTaskCount = await cacheSession.allCreatedTasks.count
      Self.log.debug(
        "Recreated background cache session \(identifier) with \(restoredTaskCount) tasks"
      )
    }
  }

  // MARK: - Scene Phase

  func handleScenePhaseChange(to phase: ScenePhase) {
    if phase == .background {
      FileLogHandler.flush()
    }
  }

  // MARK: - UNUserNotificationCenterDelegate

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    [.banner, .sound]
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse
  ) async {
    let userInfo = response.notification.request.content.userInfo

    guard let urlString = userInfo["url"] as? String,
      let url = URL(string: urlString),
      NotificationService.isNotificationURL(url)
    else {
      Self.log.warning("Notification tap: no valid notification URL in userInfo")
      Container.shared.navigation().showPodcastList(.subscribed)
      return
    }

    Self.log.debug("Notification tap: \(url)")
    await notificationService.handleIncomingURL(url)
  }
}
