// Copyright Justin Bishop, 2026

import AppIntents
import AppTelemetry
import AVFoundation
import FactoryKit
import Foundation
import GRDB
import Logging
import MediaIntents
import Nuke
import PodHavenData
import PodHavenKit
import Sentry
import SwiftUI
import Tagged
import UIKit

private final class ProbeFileManager: FileManager, @unchecked Sendable {
  override func containerURL(forSecurityApplicationGroupIdentifier groupIdentifier: String) -> URL?
  {
    URL.documentsDirectory.appendingPathComponent("widget", isDirectory: true)
  }
}

private final class ProbeDelegate: NSObject, UIApplicationDelegate {
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    let path = AppInfo.documentsDirectory.appendingPathComponent("db.sqlite").path
    guard let feed = URL(string: "https://private-sentinel.invalid/feed") else {
      fatalError("Invalid controlled feed URL")
    }
    let artwork = feed.appending(path: "image.png")
    // Artwork that can't load is an error that names its address.
    Container.shared.imagePipeline().cache[artwork] = ImageContainer(
      image: UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }
    )
    do {
      for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: path + suffix)
      {
        try FileManager.default.removeItem(atPath: path + suffix)
      }
      let queue = try DatabaseQueue(path: path)
      try Schema.makeMigrator().migrate(queue)
      try queue.write { db in
        let podcast =
          try UnsavedPodcast(
            feedURL: FeedURL(feed),
            title: "Private Sentinel Title",
            image: artwork,
            description: "Private Sentinel Description",
            link: nil
          )
          .insertAndFetch(db, as: Podcast.self)
        _ =
          try UnsavedEpisode(
            podcastId: podcast.id,
            guid: GUID("private-sentinel-guid"),
            mediaURL: MediaURL(feed.appending(path: "episode.mp3")),
            title: "Private Sentinel Episode",
            pubDate: nil,
            duration: nil,
            description: nil,
            link: nil,
            image: nil,
            cachedFilename: "private-sentinel.wav"
          )
          .insertAndFetch(db, as: Episode.self)
      }
      try queue.close()
      try writeSilence(to: CachedURL(filename: "private-sentinel.wav").rawValue)
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio, options: [])
    } catch {
      fatalError("Could not prepare controlled library: \(error)")
    }
    Container.shared.initializeAppDB()
    Container.shared.siriRequestDiagnostics().recordLaunch(at: Date())
    Container.shared.playManager().startStreamConsumers()
    Task {
      do {
        let found = try await search("Private Sentinel Episode")
        guard let episode = found.first else { fatalError("Controlled episode not found") }
        let intent = PlayAudioIntent()
        intent.audioEntity = episode
        intent.playbackAttributes = []
        _ = try await intent.perform()
        _ = try await search("Private Sentinel Missing")
      } catch {
        fatalError("Controlled Siri request failed: \(error)")
      }
    }
    return true
  }

  private func search(_ name: String) async throws -> [PlayableAudio] {
    try await AudioSearchQuery().values(for: AudioSearch(criteria: .searchQuery(name)))
  }

  private func writeSilence(to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    guard let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1),
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000 * 60)
    else { fatalError("Could not make controlled audio") }
    buffer.frameLength = buffer.frameCapacity
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
  }
}

@main
struct RequestProbe: App {
  @UIApplicationDelegateAdaptor(ProbeDelegate.self) private var delegate

  init() {
    let run = ProcessInfo.processInfo.environment["PODHAVEN_REQUEST_RUN"] ?? UUID().uuidString
    Container.shared.registerAppDB()
    Container.shared.registerAppServices()
    Container.shared.fileManager.register { ProbeFileManager() }
    Container.shared.siriCatalogFile.register {
      SiriCatalogFile(
        url: URL.documentsDirectory.appendingPathComponent("siri-media.json")
      )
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
    var configuration = AppLauncher.telemetryConfiguration
    configuration.environment = .release("diagnostics-issue-1348")
    configuration.userID = nil
    var hooks = AppLauncher.telemetryHooks
    let configureOptions = hooks.configureOptions
    hooks.configureOptions = { options in
      configureOptions(options)
      options.enableMetricKit = false
      options.enableAppHangTracking = false
      let initialScope = options.initialScope
      options.initialScope = { scope in
        let scope = initialScope(scope)
        scope.setTag(value: run, key: "diagnostic-run")
        scope.setAttribute(value: run, key: "diagnostic-run")
        return scope
      }
    }
    _ = Telemetry.start(configuration, hooks: hooks)
    LoggingSystem.bootstrap { label in
      MultiplexLogHandler(
        AppLauncher.fileLogHandlers(label: label) + [SentryLogHandler(label: label)]
      )
    }
    Log.as(LogSubsystem.App.main).debug("controlled session ready run=\(run)")
  }

  var body: some Scene {
    WindowGroup {
      Text("Controlled Siri requests")
    }
  }
}
