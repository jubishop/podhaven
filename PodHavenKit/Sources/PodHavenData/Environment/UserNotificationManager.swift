// Copyright Justin Bishop, 2025

public import FactoryKit
import Foundation
import Logging
import PodHavenKit
public import SwiftUI
import Tagged
package import UserNotifications

extension Container {
  public var userNotificationCenter: Factory<any NotifyingCenter> {
    Factory(self) { UNUserNotificationCenter.current() }
  }

  public var userNotificationManager: Factory<UserNotificationManager> {
    Factory(self) { UserNotificationManager() }.scope(.cached)
  }
}

public final class UserNotificationManager: Sendable {
  private var fileManager: any FileManaging { Container.shared.fileManager() }
  private var notificationCenter: any NotifyingCenter {
    Container.shared.userNotificationCenter()
  }

  private static let log = Log.as(LogSubsystem.NotificationService.userNotificationManager)

  // MARK: - State

  private struct Answer: Sendable {
    var check = 0
    var status: UNAuthorizationStatus?
  }

  private let checkCount = ThreadSafe(0)
  private let answer = Broadcast(
    Answer(),
    policy: .suppressDuplicates { $0.status == $1.status }
  )

  // Nil until iOS first answers. Reading registers SwiftUI observation through the Broadcast
  // registrar.
  package var authorizationStatus: UNAuthorizationStatus? { answer.current.status }

  public var isAuthorized: Bool {
    switch authorizationStatus {
    case .authorized, .provisional, .ephemeral:
      return true
    case .notDetermined, .denied, nil:
      return false
    @unknown default:
      return false
    }
  }

  public var isDenied: Bool {
    authorizationStatus == .denied
  }

  public var isNotDetermined: Bool {
    authorizationStatus == .notDetermined
  }

  // MARK: - Initialization

  fileprivate init() {}

  public func initialize() async {
    await refreshAuthorizationStatus()
  }

  // MARK: - Public Methods

  public func handleScenePhaseChange(to scenePhase: ScenePhase) async {
    guard scenePhase == .active else { return }

    await refreshAuthorizationStatus()
  }

  public func refreshAuthorizationStatus() async {
    let check = checkCount {
      $0 += 1
      return $0
    }
    let authorizationStatus = await notificationCenter.authorizationStatus()
    // Checks overlap, so an earlier one's late answer must not replace a newer status.
    answer.update {
      guard check > $0.check else { return }
      $0 = Answer(check: check, status: authorizationStatus)
    }
    Self.log.debug("Authorization status: \(String(describing: authorizationStatus))")
  }

  // Returns `true` if authorized (either already or newly granted).
  @discardableResult
  public func requestAuthorizationIfNeeded() async -> Bool {
    await refreshAuthorizationStatus()

    if isNotDetermined { return await requestAuthorization() }
    return isAuthorized
  }

  package func scheduleNewEpisodeNotification(
    podcast: Podcast,
    episodes: [Episode]
  ) async {
    guard let latestID = episodes.map(\.id.rawValue).max() else {
      Self.log.debug("Skipping notification: no episodes")
      return
    }

    // An episode left from an earlier launch may have been played since.
    let episodes = episodes.filter { !$0.started && !$0.finished }
    guard !episodes.isEmpty else {
      Self.log.debug("Skipping notification: every episode already played")
      return
    }

    await refreshAuthorizationStatus()
    guard isAuthorized else {
      Self.log.notice("Skipping notification: not authorized")
      return
    }

    // The app can end after iOS takes a notification but before its caller records that.
    let identifier = "newEpisodes-\(latestID)"
    guard await !notificationCenter.deliveredIdentifiers().contains(identifier) else {
      Self.log.notice("Skipping notification: already delivered for \(episodes.count) episodes")
      return
    }

    let content = UNMutableNotificationContent()
    content.sound = .default

    // Determine image URL: episode image for single episode, podcast image for multiple
    let imageURL: URL
    if episodes.count == 1, let episode = episodes.first {
      content.title = podcast.title
      content.body = episode.title
      content.userInfo = ["url": NotificationService.episodeURL(episode.id)]
      imageURL = episode.image ?? podcast.image
    } else {
      content.title = podcast.title
      content.body = "\(episodes.count) new episodes available"
      content.userInfo = ["url": NotificationService.podcastURL(podcast.id)]
      imageURL = podcast.image
    }

    if let attachment = await createImageAttachment(from: imageURL) {
      content.attachments = [attachment]
    }

    let request = UNNotificationRequest(
      identifier: identifier,
      content: content,
      trigger: nil
    )

    do {
      try await notificationCenter.add(request)
      Self.log.debug(
        """
        Scheduled notification for \(podcast.title):
          \(episodes.map(\.title).joined(separator: "\n  "))
        """
      )
    } catch {
      Self.log.caughtError(
        "scheduleNewEpisodeNotification: failed for \(podcast.title) (\(episodes.count) episodes)",
        error
      )
      // The system takes an attachment's file only once it schedules the request.
      for attachment in content.attachments {
        removeStagedImage(at: attachment.url)
      }
    }
  }

  // MARK: - Private Methods

  // Nil on macOS, where the app loads no artwork.
  private func createImageAttachment(from imageURL: URL) async -> UNNotificationAttachment? {
    #if canImport(UIKit)
    let tempFile = fileManager.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".jpg"
    )
    do {
      let image = try await Container.shared.loadArtwork()(imageURL)

      guard let data = image.jpegData(compressionQuality: 0.8) else {
        Self.log.warning("Failed to convert notification image to JPEG: \(imageURL)")
        return nil
      }

      // UNNotificationAttachment requires a file URL — staged to a temp file
      // rather than passed inline.
      try await fileManager.writeData(data, to: tempFile)
    } catch {
      Self.log.caughtError("createImageAttachment: failed for \(imageURL)", error)
      return nil
    }

    do {
      return try UNNotificationAttachment(
        identifier: UUID().uuidString,
        url: tempFile,
        options: nil
      )
    } catch {
      Self.log.caughtError("createImageAttachment: failed to attach \(imageURL)", error)
      removeStagedImage(at: tempFile)
      return nil
    }
    #else
    return nil
    #endif
  }

  private func removeStagedImage(at url: URL) {
    guard fileManager.fileExists(at: url) else { return }

    do {
      try fileManager.removeItem(at: url)
    } catch {
      Self.log.caughtError("removeStagedImage: failed to remove \(url)", error)
    }
  }

  private func requestAuthorization() async -> Bool {
    Self.log.debug("Requesting notification authorization")

    do {
      let granted = try await notificationCenter.requestAuthorization(
        options: [.alert, .sound, .badge]
      )

      await refreshAuthorizationStatus()

      Self.log.debug("Authorization \(granted ? "granted" : "denied")")
      return granted
    } catch {
      Self.log.caughtError("requestAuthorization: failed to request notification permission", error)
      return false
    }
  }
}
