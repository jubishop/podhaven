// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Intents
import MediaIntents
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing
import UIKit

@testable import PodHaven

@Suite("of Siri request records", .container, .timeLimit(.minutes(5)))
@MainActor struct SiriRequestDiagnosticsTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private var diagnostics: SiriRequestDiagnostics { Container.shared.siriRequestDiagnostics() }
  private var application: FakeApplication {
    Container.shared.fakeApplication()
  }
  private var reports: [[String: String]] {
    Container.shared.fakeSentrySDK().logger.records
      .filter { $0.body.hasPrefix("siriRequest ") }
      .map { record in
        let fields = record.body.split(separator: " ").dropFirst()
          .map { $0.split(separator: "=", maxSplits: 1).map(String.init) }
        return Dictionary(uniqueKeysWithValues: fields.map { ($0[0], $0.count > 1 ? $0[1] : "") })
      }
  }

  private func freeze(at date: Date) {
    Container.shared.fakeDate().freeze(at: date)
  }

  // Replaces the tracker with the one a new launch would make.
  private func relaunch(startedAt date: Date) {
    Container.shared.launchProcess.register {
      LaunchProcess(pid: 1, start: date, prewarmed: false)
    }
    Container.shared.siriRequestDiagnostics.reset(.scope)
  }

  private func summary(
    _ mode: String,
    _ outcome: String,
    at startedAt: Date,
    id: UUID = UUID(),
    requestMode: String = "name",
    matches: Int? = nil
  ) -> SiriResolutionOperation.Summary {
    var summary = SiriResolutionOperation.Summary(
      operationID: id,
      startedAt: startedAt,
      mode: mode,
      requestMode: requestMode,
      mediaType: INMediaItemType.unknown.rawValue,
      callbackMainThread: false
    )
    summary.phase = .finished
    summary.outcome = outcome
    summary.matches = matches
    summary.totalMs = 100
    return summary
  }

  private func recordInExtension(_ summaries: SiriResolutionOperation.Summary...) {
    let journal = SiriResolutionJournal(
      url: Container.shared.siriCatalogFile().url.deletingLastPathComponent()
        .appendingPathComponent(SiriAppGroupFile.extensionResolutions.rawValue),
      sessionID: "extension-session",
      version: "1",
      build: "extension-build",
      commit: "extension-commit",
      process: "extension"
    )
    for summary in summaries { journal.record(summary) }
  }

  // MARK: - App Intents

  @Test("an App Intents request that launched the app reports how it went")
  func appIntentsLaunch() async throws {
    relaunch(startedAt: now.addingTimeInterval(-2))
    application.applicationState = .background
    application.isProtectedDataAvailable = false
    application.hasCarPlayScene = true
    freeze(at: now)
    let search = diagnostics.beginSearch()
    diagnostics.searched(search, matches: 3)
    freeze(at: now.addingTimeInterval(1))
    let playback = diagnostics.beginPlayback(.appIntents)
    #expect(playback == search)
    freeze(at: now.addingTimeInterval(1.5))
    diagnostics.finish(playback, .played)
    await diagnostics.sendFinished()

    let record = try #require(reports.first)
    #expect(reports.count == 1)
    #expect(
      record == [
        "route": "appIntents", "outcome": "played", "matches": "3", "queue": "now",
        "launchedApp": "true", "launchToPlayMs": "3500", "durationMs": "1500",
        "appState": "background", "protectedData": "false", "carPlay": "true",
        "otherRoute": "none", "deferred": "false", "build": String(AppInfo.buildNumber.prefix(16)),
        "startedAt": now.ISO8601Format(.init(includingFractionalSeconds: true)),
      ]
    )
  }

  @Test("a launch is not Siri's when the app is open, or has run for a while")
  func notLaunched() async throws {
    relaunch(startedAt: now.addingTimeInterval(-2))
    freeze(at: now)
    diagnostics.finish(diagnostics.beginPlayback(.appIntents), .played)
    await diagnostics.sendFinished()

    relaunch(startedAt: now.addingTimeInterval(-60))
    application.applicationState = .background
    diagnostics.finish(diagnostics.beginPlayback(.appIntents, queue: .next), .queued)
    await diagnostics.sendFinished()

    #expect(reports.map { $0["launchedApp"] } == ["false", "false"])
    #expect(reports.map { $0["launchToPlayMs"] } == ["unknown", "unknown"])
    #expect(reports.map { $0["queue"] } == ["now", "next"])
  }

  @Test("a search that finds nothing is reported, and so is one Siri takes no further")
  func searches() async throws {
    _ = try await AudioSearchQuery().values(for: AudioSearch(criteria: .searchQuery("missing")))
    _ = try await AudioSearchQuery().values(for: AudioSearch(criteria: .searchQuery("?")))
    await diagnostics.sendFinished()
    #expect(Set(reports.map { $0["outcome"] }) == ["noMatch", "needsName"])
    #expect(reports.first { $0["outcome"] == "noMatch" }?["matches"] == "0")

    diagnostics.searched(diagnostics.beginSearch(), matches: 2)
    await diagnostics.sendFinished()
    #expect(reports.count == 2)
    diagnostics.searched(diagnostics.beginSearch(), matches: 1)
    await diagnostics.sendFinished()
    #expect(reports.count == 3)
    #expect(reports.last?["outcome"] == "abandoned")
    #expect(reports.last?["matches"] == "2")
  }

  @Test("a fixed phrase has a route of its own, and isn't what an audio search led to")
  func fixedPhrases() async throws {
    freeze(at: now)
    diagnostics.searched(diagnostics.beginSearch(), matches: 1)
    freeze(at: now.addingTimeInterval(1))
    await #expect(throws: PlayAudioFailure.nothingToPlay) {
      _ = try await PlayNextEpisodeIntent().perform()
    }
    await diagnostics.sendFinished()
    #expect(reports.count == 1)
    let record = try #require(reports.first)
    #expect(record["route"] == "appShortcut")
    #expect(record["outcome"] == "nothingToPlay")
    #expect(record["matches"] == "unknown")
    #expect(record["otherRoute"] == "appIntents")

    freeze(at: now.addingTimeInterval(2))
    let playback = diagnostics.beginPlayback(.appIntents)
    diagnostics.finish(playback, .played)
    await diagnostics.sendFinished()
    #expect(reports.last?["matches"] == "1")
    #expect(reports.last?["otherRoute"] == "appShortcut")

    freeze(at: now.addingTimeInterval(30))
    await #expect(throws: PlayAudioFailure.nothingToPlay) {
      _ = try await AudioSearchQuery().values(for: AudioSearch(criteria: .unspecified))
    }
    await diagnostics.sendFinished()
    #expect(reports.last?["route"] == "appIntents")
    #expect(reports.last?["outcome"] == "nothingToPlay")
    #expect(reports.last?["matches"] == "0")
  }

  // MARK: - SiriKit

  @Test("a request the app resolves itself is one record, from first question to playback")
  func siriKitInApp() async throws {
    freeze(at: now)
    diagnostics.siriKitArrived()
    diagnostics.resolved(summary("resolve", "needsName", at: now))
    diagnostics.resolved(
      summary("resolve", "ambiguous", at: now.addingTimeInterval(1), matches: 4)
    )
    diagnostics.resolved(
      summary(
        "resolve",
        "unique",
        at: now.addingTimeInterval(2),
        requestMode: "identifier",
        matches: 1
      )
    )
    diagnostics.resolved(summary("confirm", "unique", at: now.addingTimeInterval(2), matches: 1))
    freeze(at: now.addingTimeInterval(3))
    diagnostics.finish(diagnostics.beginPlayback(.siriKit, operationID: UUID()), .played)
    await diagnostics.sendFinished()

    #expect(reports.count == 1)
    let record = try #require(reports.first)
    #expect(record["route"] == "sirikitApp")
    #expect(record["outcome"] == "played")
    #expect(record["matches"] == "4")
    #expect(record["durationMs"] == "3000")
  }

  @Test("a failed match explains a failed playback")
  func matchFailure() async throws {
    freeze(at: now)
    let operationID = UUID()
    let id = diagnostics.beginPlayback(.siriKit, operationID: operationID)
    diagnostics.resolved(summary("handle", "noMatch", at: now, id: operationID, matches: 0))
    diagnostics.finish(id, .failed)
    diagnostics.resolved(summary("resolve", "unsupported", at: now.addingTimeInterval(20)))
    await diagnostics.sendFinished()
    #expect(reports.map { $0["outcome"] } == ["noMatch", "unsupported"])
    #expect(reports.map { $0["route"] } == ["sirikitUnknown", "sirikitApp"])
  }

  @Test("a request the extension resolved and handed over is reported once, as the extension's")
  func extensionHandover() async throws {
    relaunch(startedAt: now.addingTimeInterval(2))
    application.applicationState = .background
    recordInExtension(
      summary("resolve", "unique", at: now, matches: 1),
      summary("confirm", "unique", at: now.addingTimeInterval(1), matches: 1),
      summary("handle", "unique", at: now.addingTimeInterval(1.5), matches: 1)
    )
    freeze(at: now.addingTimeInterval(3))
    let id = diagnostics.beginPlayback(.siriKit, operationID: UUID())
    freeze(at: now.addingTimeInterval(5))
    diagnostics.finish(id, .played)
    await diagnostics.sendFinished()

    #expect(reports.count == 1)
    let record = try #require(reports.first)
    #expect(record["route"] == "sirikitExtension")
    #expect(record["outcome"] == "played")
    #expect(record["matches"] == "1")
    #expect(record["launchedApp"] == "true")
    #expect(record["launchToPlayMs"] == "3000")
    #expect(record["durationMs"] == "5000")

    relaunch(startedAt: now.addingTimeInterval(600))
    freeze(at: now.addingTimeInterval(600))
    await diagnostics.sendEarlierRequests()
    #expect(reports.count == 1)
  }

  @Test("requests that ended in the extension are reported once, at the next launch")
  func extensionOnly() async throws {
    recordInExtension(
      summary("resolve", "noMatch", at: now, matches: 0),
      summary("resolve", "ambiguous", at: now.addingTimeInterval(10), matches: 3),
      summary("resolve", "unique", at: now.addingTimeInterval(100), matches: 1),
      summary("handle", "unique", at: now.addingTimeInterval(101), matches: 1),
      summary("resolve", "unique", at: now.addingTimeInterval(200), matches: 1)
    )
    freeze(at: now.addingTimeInterval(230))
    await diagnostics.sendEarlierRequests()
    // Siri may still follow up the last request.
    #expect(reports.map { $0["outcome"] } == ["noMatch", "abandoned", "handoffLost"])
    #expect(reports.map { $0["matches"] } == ["0", "3", "1"])
    #expect(reports.allSatisfy { $0["route"] == "sirikitExtension" && $0["deferred"] == "true" })
    #expect(reports.allSatisfy { $0["build"] == "extension-build" && $0["appState"] == "unknown" })

    freeze(at: now.addingTimeInterval(300))
    await diagnostics.sendEarlierRequests()
    #expect(reports.map { $0["outcome"] }.suffix(1) == ["abandoned"])
    #expect(reports.count == 4)
  }

  // MARK: - Overlap and Interruption

  @Test("a request notes one on another route within seconds")
  func otherRoute() async throws {
    freeze(at: now)
    let first = diagnostics.beginPlayback(.appIntents)
    freeze(at: now.addingTimeInterval(2))
    let second = diagnostics.beginPlayback(.siriKit, operationID: UUID())
    diagnostics.finish(first, .superseded)
    diagnostics.finish(second, .played)
    freeze(at: now.addingTimeInterval(30))
    diagnostics.finish(diagnostics.beginPlayback(.appIntents), .played)
    await diagnostics.sendFinished()
    #expect(reports.map { $0["outcome"] } == ["superseded", "played", "played"])
    #expect(reports.map { $0["otherRoute"] } == ["sirikitApp", "appIntents", "none"])

    recordInExtension(summary("resolve", "noMatch", at: now.addingTimeInterval(61)))
    freeze(at: now.addingTimeInterval(60))
    diagnostics.finish(diagnostics.beginPlayback(.appIntents), .played)
    await diagnostics.sendFinished()
    #expect(reports.last?["otherRoute"] == "sirikitExtension")
  }

  @Test("a request the app didn't live to finish is reported at the next launch")
  func interrupted() async throws {
    freeze(at: now)
    _ = diagnostics.beginPlayback(.appIntents)
    diagnostics.siriKitArrived()
    diagnostics.resolved(summary("resolve", "unique", at: now, matches: 1))
    await diagnostics.sendFinished()
    #expect(reports.isEmpty)

    relaunch(startedAt: now.addingTimeInterval(500))
    freeze(at: now.addingTimeInterval(500))
    await diagnostics.sendEarlierRequests()
    await diagnostics.sendEarlierRequests()
    #expect(reports.map { $0["outcome"] } == ["interrupted", "abandoned"])
    #expect(reports.allSatisfy { $0["deferred"] == "true" && $0["launchedApp"] == "false" })
  }

  // MARK: - Privacy and Bounds

  @Test("turning problem reports off stops records, even of requests made before turning it on")
  func switchedOff() async throws {
    let problemReports = Container.shared.problemReports()
    try await LogCapture.withSink { sink in
      freeze(at: now)
      try problemReports.turn(on: false)
      diagnostics.finish(diagnostics.beginPlayback(.appIntents), .played)
      await diagnostics.sendFinished()
      let earlier = diagnostics.beginPlayback(.appIntents)
      freeze(at: now.addingTimeInterval(1))
      try problemReports.turn(on: true)
      diagnostics.finish(earlier, .played)
      await diagnostics.sendFinished()
      #expect(reports.isEmpty)
      // A later report attaches the log.
      #expect(!sink.captured().contains { $0.message.hasPrefix("siriRequest ") })

      diagnostics.finish(diagnostics.beginPlayback(.appIntents), .played)
      await diagnostics.sendFinished()
      #expect(reports.count == 1)
    }
  }

  @Test("a record stays short, whatever its fields hold")
  func bounds() {
    let record = SiriRequestRecord(
      route: .sirikitExtension,
      startedAt: now,
      build: String(repeating: "9", count: 500),
      outcome: .noUnplayedEpisode,
      matches: .max,
      queue: .next,
      launchedApp: false,
      launchToPlayMs: .max,
      durationMs: .max,
      appState: "background",
      protectedData: false,
      carPlay: false,
      otherRoute: .sirikitExtension,
      deferred: false
    )
    #expect(record.summary.utf8.count <= 512)
  }

  @Test("unfinished requests stay few")
  func openRequestLimit() async throws {
    for _ in 0..<30 { _ = diagnostics.beginPlayback(.appIntents) }
    relaunch(startedAt: now)
    await diagnostics.sendEarlierRequests()
    #expect(reports.count == 8)
  }
}
