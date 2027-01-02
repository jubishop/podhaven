// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Logging
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import SwiftUI
import Testing

@Suite("of QueueSpeedDiagnostics", .container, .timeLimit(.minutes(5)))
struct QueueSpeedDiagnosticsTests {
  private let diagnostics = Container.shared.queueSpeedDiagnostics()
  private let clock = Container.shared.fakeContinuousClock()

  init() {
    clock.freeze()
  }

  private func work(
    _ queue: QueueSpeedDiagnostics.Queue = .embeddings,
    _ amount: Double = 1,
    seconds: Int = 1
  ) async {
    await diagnostics.measure(queue, work: amount) { clock.advance(by: .seconds(seconds)) }
  }

  @Test("each app state's work is summed on its own")
  func separatesAppStates() async throws {
    await LogCapture.withSink { sink in
      await work(.transcription, 120, seconds: 40)
      await work(.transcription, 130, seconds: 60)
      diagnostics.handlePlaybackStatusChange(to: .playing)
      await work(.transcription, 130, seconds: 10)
      diagnostics.logSummary(for: .transcription)
      #expect(
        sink.queueSpeedSummaries() == [
          """
          event=queueSpeed queue=transcription appState=background audioSeconds=250.0 \
          wallSeconds=100.0 items=2 slowestItemSeconds=60.0 unfinishedItems=0 unfinishedSeconds=0.0
          """,
          """
          event=queueSpeed queue=transcription appState=backgroundPlaying audioSeconds=130.0 \
          wallSeconds=10.0 items=1 slowestItemSeconds=10.0 unfinishedItems=0 unfinishedSeconds=0.0
          """,
        ]
      )
    }
  }

  @Test("leaving a state reports both queues, and returning to it starts over")
  func sceneChangeReportsBothQueues() async throws {
    diagnostics.handleScenePhaseChange(to: .active)
    await LogCapture.withSink { sink in
      await work(.transcription, 120, seconds: 30)
      await work(.embeddings, seconds: 2)
      diagnostics.handleScenePhaseChange(to: .inactive)
      diagnostics.handleScenePhaseChange(to: .active)
      #expect(sink.queueSpeedSummaries().isEmpty)

      diagnostics.handleScenePhaseChange(to: .background)
      let summaries = sink.queueSpeedSummaries()
      #expect(summaries.count == 2)
      #expect(summaries.allSatisfy { $0.contains("appState=foreground") })
      #expect(summaries.contains { $0.contains("queue=transcription") })
      #expect(summaries.contains { $0.contains("queue=embeddings") && $0.contains("episodes=1.0") })

      diagnostics.handleScenePhaseChange(to: .active)
      #expect(sink.queueSpeedSummaries().count == 2)
    }
  }

  @Test("work that spans a state change is left out")
  func leavesOutWorkAcrossStateChange() async throws {
    await LogCapture.withSink { sink in
      await diagnostics.measure(.transcription, work: 120) {
        clock.advance(by: .seconds(5))
        diagnostics.handleScenePhaseChange(to: .active)
      }
      diagnostics.handleScenePhaseChange(to: .background)
      diagnostics.logSummary(for: .transcription)
      #expect(sink.queueSpeedSummaries().isEmpty)
    }
  }

  @Test("work that spans a trip out of the foreground and back is left out")
  func leavesOutWorkAcrossSceneRoundTrip() async throws {
    diagnostics.handleScenePhaseChange(to: .active)
    await LogCapture.withSink { sink in
      await diagnostics.measure(.transcription, work: 120) {
        diagnostics.handleScenePhaseChange(to: .background)
        clock.advance(by: .minutes(60))
        diagnostics.handleScenePhaseChange(to: .active)
      }
      diagnostics.logSummary(for: .transcription)
      #expect(sink.queueSpeedSummaries().isEmpty)
    }
  }

  @Test("work that spans a pause in the background is left out")
  func leavesOutWorkAcrossBackgroundPause() async throws {
    diagnostics.handlePlaybackStatusChange(to: .playing)
    await LogCapture.withSink { sink in
      await diagnostics.measure(.transcription, work: 120) {
        diagnostics.handlePlaybackStatusChange(to: .paused)
        clock.advance(by: .minutes(60))
        diagnostics.handlePlaybackStatusChange(to: .playing)
      }
      diagnostics.logSummary(for: .transcription)
      #expect(sink.queueSpeedSummaries().isEmpty)
    }
  }

  @Test("work that spans a pause in the foreground still counts")
  func countsWorkAcrossForegroundPause() async throws {
    diagnostics.handleScenePhaseChange(to: .active)
    diagnostics.handlePlaybackStatusChange(to: .playing)
    try await LogCapture.withSink { sink in
      await diagnostics.measure(.transcription, work: 120) {
        clock.advance(by: .seconds(30))
        diagnostics.handlePlaybackStatusChange(to: .paused)
      }
      diagnostics.logSummary(for: .transcription)
      let summary = try #require(sink.queueSpeedSummaries().first)
      #expect(summary.contains("appState=foreground audioSeconds=120.0 wallSeconds=30.0"))
    }
  }

  @Test("work that ends early counts its time but not its size")
  func countsUnfinishedWork() async throws {
    try await LogCapture.withSink { sink in
      await #expect(throws: CancellationError.self) {
        try await diagnostics.measure(.transcription, work: 120) {
          clock.advance(by: .seconds(90))
          throw CancellationError()
        }
      }
      diagnostics.logSummary(for: .transcription)
      let summary = try #require(sink.queueSpeedSummaries().first)
      #expect(summary.contains("audioSeconds=0.0 wallSeconds=0.0 items=0"))
      #expect(summary.contains("unfinishedItems=1 unfinishedSeconds=90.0"))
    }
  }

  @Test("summaries past the limit stay on the device until the window ends")
  func limitsWarnings() async throws {
    await LogCapture.withSink { sink in
      for _ in 0..<7 {
        await work()
        diagnostics.logSummary(for: .embeddings)
      }
      #expect(
        sink.queueSpeedLevels() == Array(repeating: .warning, count: 6) + [.info]
      )

      clock.advance(by: .minutes(15))
      await work()
      diagnostics.logSummary(for: .embeddings)
      #expect(sink.queueSpeedLevels().last == .warning)
    }
  }
}

extension LogCapture.Sink {
  fileprivate func queueSpeedSummaries() -> [String] {
    captured().map(\.message).filter { $0.contains("event=queueSpeed") }
  }

  fileprivate func queueSpeedLevels() -> [Logging.Logger.Level] {
    captured().filter { $0.message.contains("event=queueSpeed") }.map(\.level)
  }
}
