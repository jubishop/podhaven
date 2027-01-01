// Copyright Justin Bishop, 2025

import Foundation
import OSLog
import PodHavenKit
import UIKit
import UniformTypeIdentifiers

enum ShareLauncher {
  private static let log = Logger(subsystem: "PodHavenShare", category: "ShareLauncher")

  static func execute(
    from application: UIApplication,
    with extensionContext: NSExtensionContext
  ) async throws {
    guard let inputItems = extensionContext.inputItems as? [NSExtensionItem]
    else { throw ShareExtensionError.noInputItems }

    for inputItem in inputItems {
      guard let attachments = inputItem.attachments else { continue }

      for attachment in attachments {
        // Handle file URL attachments
        if attachment.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
          let shareURL = try await SharedAttachment.copyFile(
            from: attachment,
            to: try sharedContainer()
          )
          log.debug("Copied file to shared container: \(shareURL, privacy: .public)")
          try await launchPodHaven(from: application, with: shareURL)
          return
        }

        // Handle http URL attachments
        if attachment.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
          let url = try await SharedAttachment.loadURL(from: attachment)
          log.debug("Shared URL: \(url, privacy: .public)")
          try await launchPodHaven(from: application, with: url)
          return
        }
      }
    }

    throw ShareExtensionError.noURLFound
  }

  private static func sharedContainer() throws -> URL {
    guard let appGroupID = Bundle.main.infoDictionary?["AppGroupID"] as? String
    else { throw ShareExtensionError.appGroupIDMissing }

    guard
      let sharedContainer = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: appGroupID
      )
    else { throw ShareExtensionError.appGroupContainerUnavailable(appGroupID) }

    return sharedContainer
  }

  private static func launchPodHaven(from application: UIApplication, with url: URL) async throws {
    guard let scheme = Bundle.main.object(forInfoDictionaryKey: "URLScheme") as? String,
      !scheme.isEmpty
    else { throw ShareExtensionError.urlSchemeMissing }

    guard let podhavenURL = ShareExtensionContract.url(scheme: scheme, sharing: url)
    else { throw ShareExtensionError.invalidURLScheme }

    log.info("Launching PodHaven with URL: \(podhavenURL, privacy: .public)")

    await application.open(podhavenURL) { success in
      log.debug("Launch result: \(success)")
    }
  }
}
