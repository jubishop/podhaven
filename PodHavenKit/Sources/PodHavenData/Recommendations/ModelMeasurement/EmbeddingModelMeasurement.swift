// Copyright Justin Bishop, 2026

public import FactoryKit
import Foundation
import Logging
import PodHavenKit

extension Container {
  public var embeddingModelMeasurement: Factory<EmbeddingModelMeasurement> {
    Factory(self) { EmbeddingModelMeasurement() }.scope(.cached)
  }

  package var isLowPowerModeEnabled: Factory<@Sendable () -> Bool> {
    Factory(self) { { ProcessInfo.processInfo.isLowPowerModeEnabled } }.scope(.cached)
  }
}

// Compares BGE-small with the current embedding model on TestFlight testers' phones: embeds a few of the phone's
// episodes with each, reports what that took, and throws the vectors away.
public struct EmbeddingModelMeasurement: Sendable {
  private typealias AppState = QueueSpeedDiagnostics.AppState

  private enum Model: String, Sendable {
    case current
    case bgeSmall
  }

  private enum Outcome: String, Sendable {
    case completed
    case cancelled
    case failed
    case stateChanged
    case timeLimit

    var endsSession: Bool {
      switch self {
      case .cancelled, .stateChanged: true
      case .completed, .failed, .timeLimit: false
      }
    }
  }

  private struct Sessions: Codable, Equatable, Sendable {
    var started = 0
    var completed = 0
  }

  private struct History: Codable, DefaultsStorable {
    private var sessions: [String: Sessions] = [:]

    subscript(state: AppState) -> Sessions {
      get { sessions[state.rawValue, default: Sessions()] }
      set { sessions[state.rawValue] = newValue }
    }
  }

  // Both models stay partly in memory after their first use in a process, so a later session in the same one reads
  // a lower load cost and less growth.
  private struct Launch: Sendable {
    var sessionsStarted = 0
    var completedStates: Set<AppState> = []
  }

  private struct Session: Sendable {
    let mark: QueueSpeedDiagnostics.StateMark
    let number: Int
    let numberInLaunch: Int
    let texts: [Text]
    let pacer: BackgroundEmbeddingPacer?
  }

  private struct Text: Sendable {
    let title: String
    let description: String

    var byteCount: Int { title.utf8.count + description.utf8.count }
  }

  private struct PreparedModel: Sendable {
    let loadCost: ModelLoadCost?
    let specialized: Bool
    // Embeds one episode and returns how many tokens the model read, when it says.
    let embed: @Sendable (Text) async throws -> Int?
  }

  private struct Totals: Sendable {
    var episodes = 0
    var duration: Duration = .zero
    var slowestEpisode: Duration = .zero
    var cpuSeconds = 0.0
    var energyJoules = 0.0
    var inputBytes = 0
    var tokens = 0
  }

  private static let log = Log.as(LogSubsystem.Recommendations.modelMeasurement)

  private static let episodesPerSession = 16
  private static let completedSessionLimit = 4
  // Counted before each session starts, so one that ends the app can't repeat forever.
  private static let startedSessionLimit = 8
  private static let modelTimeLimit: Duration = .seconds(60)

  @DynamicInjected(\.continuousClockNow) private var continuousClockNow
  @DynamicInjected(\.isLowPowerModeEnabled) private var isLowPowerModeEnabled
  @DynamicInjected(\.problemReports) private var problemReports
  @DynamicInjected(\.processUsage) private var processUsage
  @DynamicInjected(\.queueSpeedDiagnostics) private var queueSpeedDiagnostics
  @DynamicInjected(\.recommendationRepo) private var recommendationRepo
  @DynamicInjected(\.sharedState) private var sharedState

  private var contextualEmbedding: ContextualEmbedding {
    Container.shared.contextualEmbedding()
  }

  @PersistedThreadSafe("embeddingModelMeasurement") private var history = History()
  private let launch = ThreadSafe(Launch())

  fileprivate init() {}

  // MARK: - Sessions

  // Runs a session when one is due. Call it once the real embedding work is done and the current model is loaded.
  public func measure(pacer: BackgroundEmbeddingPacer?) async {
    // A background launch may get here before the app knows how it was installed.
    await AppInfo.finalizeEnvironment()
    let mark = queueSpeedDiagnostics.stateMark
    guard AppInfo.environment == .testFlight, problemReports.isOn, !isLowPowerModeEnabled(),
      sharedState.thermalPressure.permitsDiscretionaryWork, sessionIsDue(in: mark.appState)
    else { return }

    let texts: [Text]
    do {
      texts = try await sampleTexts()
    } catch {
      Self.log.caughtError("Could not sample episodes to measure embedding models", error)
      return
    }
    guard !texts.isEmpty else { return }

    let session = startSession(mark: mark, texts: texts, pacer: pacer)
    // Taking turns at going first keeps a warmer or slower phone from favoring one model.
    let models: [Model] =
      session.number.isMultiple(of: 2) ? [.bgeSmall, .current] : [.current, .bgeSmall]
    var completed = true
    for model in models {
      let outcome = await measure(model, first: model == models.first, in: session)
      guard !outcome.endsSession else { return }
      if outcome == .failed { completed = false }
    }
    if completed { completeSession(in: mark.appState) }
  }

  private func sessionIsDue(in state: AppState) -> Bool {
    let sessions = history[state]
    return sessions.started < Self.startedSessionLimit
      && sessions.completed < Self.completedSessionLimit
      && !launch().completedStates.contains(state)
  }

  private func startSession(
    mark: QueueSpeedDiagnostics.StateMark,
    texts: [Text],
    pacer: BackgroundEmbeddingPacer?
  ) -> Session {
    Session(
      mark: mark,
      number: $history.update { history in
        history[mark.appState].started += 1
        return history[mark.appState].started
      },
      numberInLaunch: launch { launch in
        launch.sessionsStarted += 1
        return launch.sessionsStarted
      },
      texts: texts,
      pacer: pacer
    )
  }

  private func completeSession(in state: AppState) {
    $history.update { $0[state].completed += 1 }
    launch { _ = $0.completedStates.insert(state) }
  }

  private func sampleTexts() async throws -> [Text] {
    try await recommendationRepo.randomEpisodes(limit: Self.episodesPerSession)
      .map { episode in
        Text(
          title: EmbeddingService.cleanText(episode.title),
          description: EmbeddingService.cleanText(episode.description ?? "")
        )
      }
      .filter { $0.byteCount > 0 }
  }

  // MARK: - Models

  private func measure(_ model: Model, first: Bool, in session: Session) async -> Outcome {
    let usageBefore = processUsage()
    let prepared: PreparedModel
    do {
      prepared = try await prepare(model, usageBefore: usageBefore, pacer: session.pacer)
    } catch {
      return failure(error, of: model, in: session)
    }

    let (totals, outcome) = await embedTexts(with: prepared, model: model, in: session)
    let usageAfter = processUsage()
    let load = prepared.loadCost
    Self.log.warning(
      """
      event=embeddingModelSpeed model=\(model.rawValue) appState=\(session.mark.appState.rawValue) \
      outcome=\(outcome.rawValue) session=\(session.number) \
      sessionInLaunch=\(session.numberInLaunch) first=\(first) \
      thermal=\(sharedState.thermalPressure.rawValue) episodes=\(totals.episodes) \
      wallSeconds=\(totals.duration.asTimeInterval) \
      slowestEpisodeSeconds=\(totals.slowestEpisode.asTimeInterval) \
      cpuSeconds=\(totals.cpuSeconds) energyJoules=\(totals.energyJoules) \
      inputBytes=\(totals.inputBytes) tokens=\(totals.tokens) \
      loadSeconds=\(load?.seconds ?? .nan) loadCPUSeconds=\(load?.cpuSeconds ?? .nan) \
      loadMegabytes=\(load?.megabytes ?? .nan) specialized=\(prepared.specialized) \
      startMegabytes=\(usageBefore.megabytes) endMegabytes=\(usageAfter.megabytes) \
      peakMegabytes=\(usageAfter.peakMegabytes) \
      peakGrowthMegabytes=\(usageAfter.peakMegabytes - usageBefore.peakMegabytes)
      """
    )
    return outcome
  }

  private func prepare(
    _ model: Model,
    usageBefore: ProcessUsage,
    pacer: BackgroundEmbeddingPacer?
  ) async throws -> PreparedModel {
    switch model {
    case .current:
      let contextualEmbedding = contextualEmbedding
      return PreparedModel(loadCost: await contextualEmbedding.loadCost, specialized: false) {
        _ = try await EmbeddingService.computeEpisodeEmbedding(
          cleanedTitle: $0.title,
          cleanedDescription: $0.description,
          embedding: contextualEmbedding,
          podcastVector: nil
        )
        return nil
      }
    case .bgeSmall:
      let startedAt = continuousClockNow()
      let bgeSmall = try await BGESmall.load()
      let loadCost = ModelLoadCost(
        duration: continuousClockNow() - startedAt,
        from: usageBefore,
        to: processUsage()
      )
      await pacer?.recordWork(since: startedAt)
      return PreparedModel(loadCost: loadCost, specialized: bgeSmall.specialized) {
        try await bgeSmall.embedding(title: $0.title, description: $0.description).tokenCount
      }
    }
  }

  private func embedTexts(
    with prepared: PreparedModel,
    model: Model,
    in session: Session
  ) async -> (Totals, Outcome) {
    var totals = Totals()
    for text in session.texts {
      guard totals.duration < Self.modelTimeLimit else { return (totals, .timeLimit) }
      let startedAt: ContinuousClock.Instant
      let usageBefore: ProcessUsage
      let tokenCount: Int?
      do {
        try Task.checkCancellation()
        startedAt = try await session.pacer?.waitBeforeNextWork() ?? continuousClockNow()
        usageBefore = processUsage()
        tokenCount = try await prepared.embed(text)
      } catch {
        return (totals, failure(error, of: model, in: session))
      }
      let duration = continuousClockNow() - startedAt
      let usageAfter = processUsage()
      await session.pacer?.recordWork(since: startedAt)

      guard queueSpeedDiagnostics.stateMark == session.mark else { return (totals, .stateChanged) }
      totals.episodes += 1
      totals.duration += duration
      totals.slowestEpisode = max(totals.slowestEpisode, duration)
      totals.cpuSeconds += usageAfter.cpuSeconds - usageBefore.cpuSeconds
      totals.energyJoules += usageAfter.energyJoules - usageBefore.energyJoules
      totals.inputBytes += text.byteCount
      totals.tokens += tokenCount ?? 0
    }
    return (totals, .completed)
  }

  private func failure(_ error: any Error, of model: Model, in session: Session) -> Outcome {
    guard !(error is CancellationError) else { return .cancelled }
    Self.log.caughtError(
      """
      event=embeddingModelFailure model=\(model.rawValue) \
      appState=\(session.mark.appState.rawValue) session=\(session.number)
      """,
      error,
      level: .warning
    )
    return .failed
  }
}
