// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Logging
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

private final class SilenceDiagnosticsBundle: NSObject {}

@Suite("Silence analysis diagnostics", .container)
struct SilenceDiagnosticsTests {
  private let identifier = "\(AppInfo.bundleIdentifier).silenceAnalysis"

  private func prepare() async throws -> URL {
    let episode = try await Create.podcastEpisode()
    let download = try await CacheHelpers.downloadToCache(episode.id)
    try await CacheHelpers.simulateBackgroundFinish(download)
    let url = try await CacheHelpers.waitForCached(episode.id).rawValue
    let fixture = try #require(
      Bundle(for: SilenceDiagnosticsBundle.self)
        .url(forResource: "silence-mono-vbr", withExtension: "mp3")
    )
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try FileManager.default.copyItem(at: fixture, to: url)
    Container.shared.userSettings().$silenceMode.new(.balanced)
    Container.shared.silenceProcessor().register()
    let scheduler = Container.shared.fakeBGTaskScheduler()
    try await Wait.until {
      scheduler.pendingIdentifiers.contains(identifier)
    } _: {
      "Silence work was not scheduled"
    }
    return url
  }

  @Test("fast background scans keep complete correlated summaries below warning")
  func fastCompletion() async throws {
    _ = try await prepare()
    Container.shared.fakeContinuousClock().freeze()
    let scheduler = Container.shared.fakeBGTaskScheduler()
    let entries = try await LogCapture.withSink { sink in
      Container.shared.continuousClockNow.reset(.scope)
      let task = try #require(scheduler.launchTask(withIdentifier: identifier))
      try await Wait.until {
        task.completionCount == 1
      } _: {
        "Silence work did not finish"
      }
      #expect(task.completionResults == [true])
      return sink.captured()
    }
    let summary = try #require(entries.first { $0.message.contains("event=silenceRunFinished") })
    #expect(summary.level == .info)
    for field in [
      "mode=background", "outcome=completed", "publishedFiles=1", "completedFiles=1",
      "discardedAudioSeconds=0.0", "runID=", "processCPUSeconds=", "thermal=nominal",
      "transcriptionActive=false", "embeddingActive=false", "taskPriority=", "sessionRuns=1",
    ] {
      #expect(summary.message.contains(field), "Missing field: \(field)")
    }
    #expect(entries.filter { $0.label.contains("Silence") && $0.level >= .warning }.isEmpty)
  }

  @Test("a run reports embedding work that overlapped it")
  func embeddingOverlap() async throws {
    let repo = Container.shared.fakeRecommendationRepo()
    let scheduler = Container.shared.fakeBGTaskScheduler()
    let (_, episodes) = try await RecommendationHelpers.createPodcastWithEpisodes(count: 1)
    repo.armEmbeddingsGate(matching: Set(episodes.map(\.id)))
    defer { repo.releaseEmbeddingsGate() }
    Container.shared.embeddingProcessor().register()
    let task = try #require(
      scheduler.launchTask(withIdentifier: "\(AppInfo.bundleIdentifier).embeddingComputation")
    )
    try await Wait.until(
      { repo.isEmbeddingsGateSuspended },
      { "Embedding work did not start" }
    )

    let run = Container.shared.silenceDiagnostics().startRun(id: UUID(), background: true)
    let active = LogCapture.withSink { sink in
      run.beginAttempt(filename: "fixture", generation: "concurrent-embedding")
      run.progress(processedSeconds: 1, totalSeconds: 1)
      return sink.captured()
    }
    #expect(active.last?.message.contains("embeddingActive=true") == true)

    repo.releaseEmbeddingsGate()
    try await task.completed.wait()
    let completed = LogCapture.withSink { sink in
      run.finishAttempt(.published)
      run.finish(expired: false)
      return sink.captured()
    }
    #expect(completed.last?.message.contains("embeddingActive=false") == true)
    #expect(completed.last?.message.contains("embeddingObserved=true") == true)
  }

  @Test("a slow scan notes progress during decoding and once at completion without buffer spam")
  func slowScan() async throws {
    _ = try await prepare()
    let scheduler = Container.shared.fakeBGTaskScheduler()
    let base = ContinuousClock.now
    let entries = try await LogCapture.withSink { sink in
      Container.shared.continuousClockNow.context(.test) {
        {
          if sink.captured().contains(where: { $0.message.contains("event=silenceAttemptStarted") })
          {
            return base.advanced(by: .seconds(20))
          }
          return base
        }
      }
      Container.shared.continuousClockNow.reset(.scope)
      let task = try #require(scheduler.launchTask(withIdentifier: identifier))
      try await Wait.until {
        task.completionCount == 1
      } _: {
        "Silence work did not finish"
      }
      #expect(task.completionResults == [true])
      return sink.captured()
    }
    #expect(entries.filter { $0.label.contains("Silence") && $0.level >= .warning }.isEmpty)
    let notices = entries.filter { $0.label.contains("Silence") && $0.level == .notice }
    #expect(notices.count == 2)
    let early = try #require(notices.first { $0.message.contains("event=silenceRunSlow") })
    #expect(early.message.contains("publishedFiles=0"))
    #expect(early.message.contains("wallSeconds=20.0"))
    #expect(early.message.contains("outcome=running"))
    let earlyIndex = try #require(entries.firstIndex { $0.message == early.message })
    let completionIndex = try #require(
      entries.firstIndex { $0.message.contains("event=silenceAttemptFinished") }
    )
    #expect(earlyIndex < completionIndex)
    #expect(notices.last?.message.contains("outcome=completed") == true)
  }

  @Test(
    "interruption retains discarded progress without publishing a silence map",
    arguments: ["backgroundExpiration", "thermal", "eligibility"]
  )
  func interruptedScan(_ stopReason: String) async throws {
    let url = try await prepare()
    let scheduler = Container.shared.fakeBGTaskScheduler()
    let running = ThreadSafe<FakeBGTask?>(nil)
    let base = ContinuousClock.now
    let entries = try await LogCapture.withSink { sink in
      Container.shared.continuousClockNow.context(.test) {
        {
          if sink.captured().contains(where: { $0.message.contains("event=silenceAttemptStarted") })
          {
            switch stopReason {
            case "thermal": Container.shared.sharedState().setThermalPressure(.serious)
            case "eligibility": Container.shared.userSettings().$silenceMode.new(.off)
            default: running()?.expire()
            }
          }
          return base
        }
      }
      Container.shared.continuousClockNow.reset(.scope)
      let task = try #require(scheduler.launchTask(withIdentifier: identifier))
      running(task)
      try await Wait.until {
        task.completionCount == 1
      } _: {
        "Silence work did not finish"
      }
      if stopReason == "backgroundExpiration" {
        #expect(task.completionResults == [false])
      }
      return sink.captured()
    }
    let summary = try #require(entries.first { $0.message.contains("event=silenceRunFinished") })
    #expect(summary.level == (stopReason == "thermal" ? .notice : .info))
    #expect(summary.message.contains("stopReason=\(stopReason)"))
    #expect(summary.message.contains("publishedFiles=0"))
    #expect(!summary.message.contains("discardedAudioSeconds=0.0"))
    #expect(
      summary.message.contains("expirationCount=\(stopReason == "backgroundExpiration" ? 1 : 0)")
    )
    #expect(
      try await Container.shared.silenceStore().content(for: url.lastPathComponent)?.map == nil
    )
  }
}
