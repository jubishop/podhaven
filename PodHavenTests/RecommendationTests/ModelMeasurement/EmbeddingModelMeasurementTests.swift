// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Logging
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import SwiftUI
import Testing

@testable import PodHaven

@Suite("of EmbeddingModelMeasurement", .container, .timeLimit(.minutes(5)))
struct EmbeddingModelMeasurementTests {
  private let clock = Container.shared.fakeContinuousClock()
  private let diagnostics = Container.shared.queueSpeedDiagnostics()
  private let sharedState = Container.shared.sharedState()
  private let usage = ThreadSafe(
    ProcessUsage(cpuSeconds: 0, energyJoules: 0, megabytes: 100, peakMegabytes: 200)
  )

  private var repo: FakeRecommendationRepo {
    Container.shared.fakeRecommendationRepo()
  }

  init() async {
    clock.freeze()
    AppInfo.environment = .testFlight
    let usage = usage
    Container.shared.processUsage.context(.test) { { usage() } }
    let embedText = work(seconds: 0.25, cpuSeconds: 0.125, energyJoules: 0.5)
    await Container.shared
      .useEmbeddable(
        ScriptedEmbeddable { _ in
          embedText()
          return [1, 0, 0]
        }
      )
      .loadAssetsIfAvailable()
    useBGESmall()
  }

  // MARK: - Helpers

  private func work(
    seconds: Double,
    cpuSeconds: Double = 0,
    energyJoules: Double = 0
  ) -> @Sendable () -> Void {
    let clock = clock
    let usage = usage
    return {
      clock.advance(by: .seconds(seconds))
      usage {
        $0.cpuSeconds += cpuSeconds
        $0.energyJoules += energyJoules
      }
    }
  }

  private func useBGESmall(
    tokens: ThreadSafe<Int> = ThreadSafe(0),
    beforeEach: @escaping @Sendable () throws -> Void = {}
  ) {
    let usage = usage
    let load = work(seconds: 1.5, cpuSeconds: 0.75)
    let embedText = work(seconds: 0.125, cpuSeconds: 0.25, energyJoules: 1)
    Container.shared.useBGESmall(
      ScriptedEmbeddingFunction { tokenIDs in
        try beforeEach()
        embedText()
        tokens { $0 += tokenIDs.count }
        return [1, 0]
      },
      specialized: true,
      onLoad: {
        load()
        usage {
          $0.megabytes += 12
          $0.peakMegabytes += 20
        }
      }
    )
  }

  private func createEpisodes(count: Int = 2) async throws {
    _ = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: count,
      episodeDescriptions: (0..<count).map { "How people learned about number \($0)" }
    )
  }

  // Measures as a new launch would, and returns what it logged.
  private func measureAfterRelaunch(pacer: BackgroundEmbeddingPacer? = nil) async -> [String] {
    Container.shared.embeddingModelMeasurement.reset(.scope)
    return await measure(pacer: pacer)
  }

  private func measure(pacer: BackgroundEmbeddingPacer? = nil) async -> [String] {
    let measurement = Container.shared.embeddingModelMeasurement()
    return await LogCapture.withSink { sink in
      // A task of its own, which a test can cancel.
      await Task { await measurement.measure(pacer: pacer) }.value
      return sink.captured()
        .filter { $0.level >= .warning }
        .map(\.message)
    }
  }

  private func models(in lines: [String]) -> [String] {
    lines.compactMap { value("model", in: $0) }
  }

  private func value(_ name: String, in line: String) -> String? {
    line.split(separator: " ")
      .first { $0.hasPrefix("\(name)=") }
      .map { String($0.dropFirst(name.count + 1)) }
  }

  // MARK: - Readings

  @Test("a session reports what each model took to embed the same episodes")
  func reportsBothModels() async throws {
    try await createEpisodes()
    let tokens = ThreadSafe(0)
    useBGESmall(tokens: tokens)

    let lines = await measure()

    let bytes = try await repo.randomEpisodes(limit: 2)
      .reduce(0) { $0 + $1.title.utf8.count + ($1.description ?? "").utf8.count }
    #expect(
      lines == [
        """
        event=embeddingModelSpeed model=current appState=background outcome=completed session=1 \
        sessionInLaunch=1 first=true thermal=nominal episodes=2 wallSeconds=1.0 \
        slowestEpisodeSeconds=0.5 cpuSeconds=0.5 energyJoules=2.0 inputBytes=\(bytes) tokens=0 \
        loadSeconds=0.0 loadCPUSeconds=0.0 loadMegabytes=0.0 specialized=false \
        startMegabytes=100.0 endMegabytes=100.0 peakMegabytes=200.0 peakGrowthMegabytes=0.0
        """,
        """
        event=embeddingModelSpeed model=bgeSmall appState=background outcome=completed session=1 \
        sessionInLaunch=1 first=false thermal=nominal episodes=2 wallSeconds=0.25 \
        slowestEpisodeSeconds=0.125 cpuSeconds=0.5 energyJoules=2.0 inputBytes=\(bytes) \
        tokens=\(tokens()) loadSeconds=1.5 loadCPUSeconds=0.75 loadMegabytes=12.0 \
        specialized=true startMegabytes=100.0 endMegabytes=112.0 peakMegabytes=220.0 \
        peakGrowthMegabytes=20.0
        """,
      ]
    )
    #expect(tokens() > 0)
  }

  @Test("a session embeds a small sample and saves none of its vectors")
  func leavesLibraryAlone() async throws {
    try await createEpisodes(count: 20)

    let lines = await measure()

    #expect(lines.map { value("episodes", in: $0) } == ["16", "16"])
    #expect(repo.calls(of: MethodCall<Int>.self).map(\.parameters) == [16])
    let ids = try await repo.randomEpisodes(limit: 20).map(\.id)
    #expect(try await repo.embeddings(for: ids).isEmpty)
  }

  // MARK: - When it runs

  enum Obstacle: CaseIterable {
    case appStore
    case reportsOff
    case lowPowerMode
    case heat
  }

  @Test(
    "nothing is measured when the phone or its owner rules it out",
    arguments: Obstacle.allCases
  )
  func respectsObstacle(_ obstacle: Obstacle) async throws {
    try await createEpisodes()
    switch obstacle {
    case .appStore: AppInfo.environment = .appStore
    case .reportsOff: try await Container.shared.problemReports().turn(on: false)
    case .lowPowerMode: Container.shared.isLowPowerModeEnabled.context(.test) { { true } }
    case .heat: sharedState.$thermalPressure.new(.serious)
    }

    #expect(await measure().isEmpty)
    #expect(repo.calls(of: MethodCall<Int>.self).isEmpty)
  }

  @Test("an empty library uses up no session")
  func emptyLibrary() async throws {
    #expect(await measure().isEmpty)

    try await createEpisodes()
    #expect(await measure().map { value("session", in: $0) } == ["1", "1"])
  }

  @Test("each app state gets four sessions, one per launch, and the models take turns going first")
  func limitsSessions() async throws {
    try await createEpisodes()

    var firstModels: [String?] = []
    for _ in 1...4 {
      firstModels.append(models(in: await measureAfterRelaunch()).first)
      #expect(await measure().isEmpty)
    }
    #expect(firstModels == ["current", "bgeSmall", "current", "bgeSmall"])
    #expect(await measureAfterRelaunch().isEmpty)

    diagnostics.handleScenePhaseChange(to: .active)
    let foreground = await measure()
    #expect(foreground.map { value("appState", in: $0) } == ["foreground", "foreground"])
    #expect(foreground.map { value("session", in: $0) } == ["1", "1"])
  }

  // MARK: - Interruptions

  @Test("a model that keeps failing is tried eight times, without logging episode text")
  func limitsFailures() async throws {
    try await createEpisodes()
    useBGESmall { throw TestError.simulatedFailure }

    for session in 1...8 {
      let lines = await measure()
      let failures = lines.filter { $0.contains("event=embeddingModelFailure model=bgeSmall") }
      #expect(failures.count == 1)
      #expect(failures.allSatisfy { $0.contains("session=\(session)") })
      let speeds = lines.filter { $0.contains("event=embeddingModelSpeed model=bgeSmall") }
      #expect(speeds.map { value("outcome", in: $0) } == ["failed"])
      #expect(!lines.contains { $0.contains("How people learned") })
    }
    #expect(await measure().isEmpty)
  }

  @Test("a change of app state ends the session, and leaves out the episode it interrupted")
  func stopsAtStateChange() async throws {
    try await createEpisodes()
    let embedded = ThreadSafe(0)
    let diagnostics = diagnostics
    let embedText = work(seconds: 1)
    await Container.shared
      .useEmbeddable(
        ScriptedEmbeddable { _ in
          embedText()
          // The second episode's title.
          if embedded({
            $0 += 1
            return $0
          }) == 3 {
            diagnostics.handleScenePhaseChange(to: .active)
          }
          return [1, 0, 0]
        }
      )
      .loadAssetsIfAvailable()

    let lines = await measure()

    #expect(models(in: lines) == ["current"])
    #expect(lines.map { value("outcome", in: $0) } == ["stateChanged"])
    #expect(lines.map { value("appState", in: $0) } == ["background"])
    #expect(lines.map { value("episodes", in: $0) } == ["1"])
  }

  @Test("a cancelled session stops quietly, and another can follow in the same launch")
  func stopsWhenCancelled() async throws {
    try await createEpisodes()
    useBGESmall { unsafe withUnsafeCurrentTask { unsafe $0?.cancel() } }

    let lines = await measure()
    #expect(models(in: lines) == ["current", "bgeSmall"])
    #expect(lines.map { value("outcome", in: $0) } == ["completed", "cancelled"])

    useBGESmall()
    #expect(await measure().map { value("session", in: $0) } == ["2", "2"])
  }

  @Test("a slow model stops at its time limit")
  func stopsAtTimeLimit() async throws {
    try await createEpisodes(count: 5)
    useBGESmall(beforeEach: work(seconds: 25))

    let lines = await measure()

    #expect(lines.map { value("outcome", in: $0) } == ["completed", "timeLimit"])
    #expect(lines.map { value("episodes", in: $0) } == ["5", "3"])
  }

  @Test("a background session shares the pacing of the work before it")
  func pacesBackgroundSession() async throws {
    try await createEpisodes()
    let sleeper = try #require(Container.shared.sleeper() as? FakeSleeper)
    let pacer = BackgroundEmbeddingPacer(
      clockNow: Container.shared.continuousClockNow(),
      sleeper: sleeper
    )
    let startedAt = clock.now
    clock.advance(by: .seconds(30))
    await pacer.recordWork(since: startedAt)

    async let lines = measure(pacer: pacer)
    for _ in 1...4 {
      try await sleeper.waitForSleepRequests(count: 1)
      let delay = try #require(sleeper.pendingDurations().first)
      clock.advance(by: delay)
      await sleeper.advanceTime(by: delay)
    }

    // The pauses aren't part of either model's time.
    #expect(await lines.map { value("wallSeconds", in: $0) } == ["1.0", "0.25"])
  }
}
