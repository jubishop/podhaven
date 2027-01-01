// Copyright Justin Bishop, 2025

public import FactoryKit
public import Foundation
import Logging

extension Container {
  // The bundle of the app or extension that the process runs, which a package's tests don't have.
  public var mainBundle: Factory<any BundleIdentifying> {
    Factory(self) { Bundle.main }
  }
}

public enum AppInfo {
  private static let log = Log.as(LogSubsystem.App.appInfo)

  // MARK: - Build Info

  // Read without the container, since a log handler reads these on its own queue while the thread
  // that waits for it may hold the container's lock.

  public static var version: String {
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
  }

  public static var buildNumber: String {
    Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown"
  }

  public static var gitCommitHash: String {
    Bundle.main.infoDictionary?["GitCommitHash"] as? String ?? "Unknown"
  }

  // Computed once: Sentry forwards every warning with this value. Failures log
  // below the Sentry handler's level so reading it never re-enters that handler.
  public static let buildDate: Date = {
    guard let infoPath = Bundle.main.path(forResource: "Info", ofType: "plist")
    else {
      log.info("Info.plist not found, returning current date as buildDate")
      return Date()
    }

    do {
      let infoAttr = try FileManager.default.attributesOfItem(atPath: infoPath)
      if let infoDate = infoAttr[FileAttributeKey.creationDate] as? Date {
        return infoDate
      }
      log.info("Info.plist has no creationDate attribute, returning current date as buildDate")
      return Date()
    } catch {
      log.caughtError(
        "Failed to read Info.plist attributes at \(infoPath)",
        error,
        level: .info
      )
      return Date()
    }
  }()

  // MARK: - Data Storage

  public static var appGroupID: String {
    guard let groupID = Container.shared.mainBundle().infoDictionary?["AppGroupID"] as? String
    else {
      Assert.fatal("AppGroupID not found in Info.plist")
    }
    return groupID
  }

  public static var bundleIdentifier: String {
    guard let identifier = Container.shared.mainBundle().bundleIdentifier else {
      Assert.fatal("The main bundle has no identifier")
    }
    return identifier
  }

  static var dataDirectoryName: String? {
    switch bundleIdentifier {
    case "com.artisanalsoftware.PodHaven.dev":
      return "PodHavenDev"
    default:
      return nil  // Use root Documents directory for production
    }
  }

  public static var documentsDirectory: URL {
    guard
      let baseURL = Container.shared.fileManager()
        .urls(for: .documentDirectory, in: .userDomainMask).first
    else {
      Assert.fatal("Documents directory not found")
    }

    // Production uses root Documents directory to preserve existing data
    guard let subdirectory = dataDirectoryName
    else { return baseURL }

    // Development builds use subdirectories
    let dataDir = baseURL.appendingPathComponent(subdirectory)
    do {
      try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
    } catch {
      Assert.fatal("Failed to create documents directory at \(dataDir): \(error)")
    }

    return dataDir
  }

  public static var logFileURL: URL {
    documentsDirectory.appendingPathComponent("log.ndjson")
  }

  public static let logMaxFileSizeBytes = 4_000_000
  public static let logTargetFileSizeBytes = 3_000_000

  public static let recentLogMaxFileSizeBytes = 128 * 1024
  public static let recentLogTargetFileSizeBytes = recentLogMaxFileSizeBytes * 3 / 4

  public static var recentLogFileURL: URL {
    documentsDirectory.appendingPathComponent("recent-log.ndjson")
  }

  public static var applicationSupportDirectory: URL {
    guard
      let baseURL = Container.shared.fileManager()
        .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    else {
      Assert.fatal("Application support directory not found")
    }

    // Production uses root Documents directory to preserve existing data
    guard let subdirectory = dataDirectoryName
    else { return baseURL }

    // Development builds use subdirectories
    let dataDir = baseURL.appendingPathComponent(subdirectory)
    do {
      try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
    } catch {
      Assert.fatal("Failed to create application support directory at \(dataDir): \(error)")
    }

    return dataDir
  }
}
