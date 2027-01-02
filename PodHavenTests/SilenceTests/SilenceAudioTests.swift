// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import SwiftUI
import Tagged
import Testing

@testable import PodHaven

private final class SilenceAudioBundle: NSObject {}

@Suite("Silence audio decoding", .container)
struct SilenceAudioTests {
  @Test("registration waits for a foreground signal or an OS background grant")
  func backgroundRegistration() async throws {
    let episode = try await Create.podcastEpisode()
    let task = try await CacheHelpers.downloadToCache(episode.id)
    try await CacheHelpers.simulateBackgroundFinish(task)
    let url = try await CacheHelpers.waitForCached(episode.id)
    Container.shared.userSettings().$silenceMode.new(.balanced)
    let scheduler = Container.shared.fakeBGTaskScheduler()
    Container.shared.silenceProcessor().register()
    try await Wait.until(maxAttempts: 200) {
      scheduler.pendingIdentifiers.contains("\(AppInfo.bundleIdentifier).silenceAnalysis")
    } _: {
      "Background-only registration did not request an OS work grant"
    }
    #expect(
      try await Container.shared.silenceStore().content(for: url.lastPathComponent)?.map == nil
    )
  }

  @Test(
    "real MP3 and AAC decoders preserve tones and opposite-phase stereo",
    arguments: ["mp3", "m4a"]
  )
  func decode(_ fileExtension: String) async throws {
    let name = fileExtension == "mp3" ? "silence-mono-vbr" : "silence-stereo"
    let url = try #require(
      Bundle(for: SilenceAudioBundle.self).url(forResource: name, withExtension: fileExtension)
    )
    let map = try await SilenceAnalyzer.analyze(url, progress: { _, _ in })
    #expect(map.isValid)
    #expect(map.medium.count == 8)
    #expect(map.low.count == 8)
    #expect(map.high.count == 8)
    for (index, interval) in map.high.enumerated() {
      #expect(abs(interval.start - (Double(index) * 4 + 2)) < 0.1)
      #expect(abs(interval.end - (Double(index) * 4 + 4)) < 0.1)
    }
  }

  @Test("more concurrent decodes than the cooperative pool has threads all finish")
  func concurrentDecodes() async throws {
    let bundle = Bundle(for: SilenceAudioBundle.self)
    let urls = [
      try #require(bundle.url(forResource: "silence-mono-vbr", withExtension: "mp3")),
      try #require(bundle.url(forResource: "silence-stereo", withExtension: "m4a")),
    ]
    let count = ProcessInfo.processInfo.activeProcessorCount * 2
    let maps = try await withThrowingTaskGroup { group in
      for index in 0..<count {
        let url = urls[index % urls.count]
        group.addTask { try await SilenceAnalyzer.analyze(url, progress: { _, _ in }) }
      }
      return try await group.reduce(into: [SilenceMap]()) { $0.append($1) }
    }
    #expect(maps.count == count)
    #expect(maps.allSatisfy { $0.high.count == 8 })
  }

  @Test("decode failures never publish an empty successful map")
  func invalidFile() async throws {
    let url = TestFiles.uniqueURL().appendingPathExtension("mp3")
    try Data("not audio".utf8).write(to: url)
    await #expect(throws: (any Error).self) {
      try await SilenceAnalyzer.analyze(url, progress: { _, _ in })
    }
  }

  @Test("an eligible download outside the queue is analyzed after thermal recovery")
  func nonQueuedDownload() async throws {
    let episode = try await Create.podcastEpisode()
    let task = try await CacheHelpers.downloadToCache(episode.id)
    try await CacheHelpers.simulateBackgroundFinish(task)
    let url = try await CacheHelpers.waitForCached(episode.id)
    let fixture = try #require(
      Bundle(for: SilenceAudioBundle.self)
        .url(forResource: "silence-mono-vbr", withExtension: "mp3")
    )
    try FileManager.default.createDirectory(
      at: url.rawValue.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try FileManager.default.copyItem(at: fixture, to: url.rawValue)
    let state = Container.shared.sharedState()
    state.setThermalPressure(.serious)
    try await Container.shared.appDB().writer
      .write { db in
        try db.execute(
          sql:
            "UPDATE cachedAudioContent SET detectorVersion = 1, analysis = ?, failureCount = 2 WHERE filename = ?",
          arguments: [Data(#"{"duration":32,"intervals":[]}"#.utf8), url.lastPathComponent]
        )
      }

    Container.shared.userSettings().$silenceMode.new(.balanced)
    Container.shared.silenceProcessor().register()
    Container.shared.silenceProcessor().handleScenePhaseChange(to: .active)
    let store = Container.shared.silenceStore()
    #expect(try await Container.shared.repo().episode(episode.id)?.queueOrder == nil)
    #expect(try await store.content(for: url.lastPathComponent)?.map == nil)
    state.setThermalPressure(.nominal)
    let prepared: SilenceMap = try await Wait.forValue {
      try await store.content(for: url.lastPathComponent)?.map
    }
    #expect(prepared.high.count == 8)
    #expect(prepared.medium.count == 8)
    #expect(prepared.low.count == 8)
    Container.shared.userSettings().$silenceMode.new(.off)
    #expect(try await store.content(for: url.lastPathComponent)?.map == prepared)
    Container.shared.silenceProcessor().handleScenePhaseChange(to: .background)
  }
}
