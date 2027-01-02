// Copyright Justin Bishop, 2026

public import FactoryKit
import Foundation
import GRDB
import Logging
import PodHavenKit
public import SwiftUI

// MARK: - Container

extension Container {
  public var embeddingProcessor: Factory<EmbeddingProcessor> {
    Factory(self) { EmbeddingProcessor() }.scope(.cached)
  }
}

// MARK: - EmbeddingProcessor

public struct EmbeddingProcessor: Sendable {
  @DynamicInjected(\.continuousClockNow) private var continuousClockNow
  @DynamicInjected(\.longLivedTasks) private var longLivedTasks
  @DynamicInjected(\.observatory) private var observatory
  @DynamicInjected(\.queueSpeedDiagnostics) private var queueSpeedDiagnostics
  @DynamicInjected(\.recommendationRepo) private var recommendationRepo
  @DynamicInjected(\.sleeper) private var sleeper
  @DynamicInjected(\.taskPriority) private var taskPriority

  private var contextualEmbedding: ContextualEmbedding {
    Container.shared.contextualEmbedding()
  }

  private static let log = Log.as(LogSubsystem.Recommendations.processor)

  private static let backgroundTaskIdentifier = "\(AppInfo.bundleIdentifier).embeddingComputation"
  private static let workSliceSize = 16

  // What the app runs after the embedding work: in the foreground, once no episode is left to embed,
  // and in the background, at the end of each grant that drained, which passes the pacer it used.
  public typealias AfterDrain = @Sendable (BackgroundEmbeddingPacer?) async -> Void

  private let afterDrain = ThreadSafe<AfterDrain>({ _ in })
  private let backgroundTaskScheduler: BackgroundTaskScheduler
  private let foregroundTask = ThreadSafe<Task<Void, Never>?>(nil)
  private let registrationReconciliationOnce = Once()
  private let thermalPressure = ThreadSafe(ThermalPressure.nominal)

  private enum ProcessingMode: String, Sendable {
    case foreground
    case background
  }

  private enum SceneState: Equatable {
    case foreground(UUID)
    case background

    var activation: UUID? {
      guard case .foreground(let activation) = self else { return nil }
      return activation
    }
  }

  private enum DrainState: String, Sendable {
    case deferred
    case empty
    case pending
  }

  private enum DrainOwnership: Sendable {
    case available
    case held
    case heldWithForegroundRetry
  }

  private enum DrainTrigger {
    case demand
    case ownershipRelease
  }

  private struct DrainResult: Sendable {
    let state: DrainState
    let processedCount: Int
    let failedEpisodeCount: Int
    let duration: Duration
  }

  private let sceneState = ThreadSafe(SceneState.background)
  private let drainOwnership = ThreadSafe(DrainOwnership.available)

  public var isComputing: Bool {
    switch drainOwnership() {
    case .available: false
    case .held, .heldWithForegroundRetry: true
    }
  }

  fileprivate init() {
    backgroundTaskScheduler = BackgroundTaskScheduler(
      identifier: Self.backgroundTaskIdentifier,
      cadence: .minutes(1),
      taskType: .processing(requiresNetworkConnectivity: false),
      executionPriority: .background,
      schedulingMode: .onDemand { Container.shared.embeddingWorkDemand().hasWork },
      expirationBehavior: .awaitCancellation
    )
  }

  // MARK: - Registration

  public func register(afterDrain action: @escaping AfterDrain = { _ in }) {
    afterDrain(action)
    backgroundTaskScheduler.register { complete in
      Self.log.info("Starting embedding background task")

      guard thermalPressure().permitsDiscretionaryWork else {
        Self.log.info("Embedding background task deferred for thermal pressure")
        complete(true)
        return
      }

      await contextualEmbedding.loadAssetsIfAvailable()
      guard contextualEmbedding.assetsLoaded.isOpen else {
        Self.log.info("Contextual embedding assets not available yet, skipping")
        complete(true)
        return
      }

      let pacer = BackgroundEmbeddingPacer(clockNow: continuousClockNow, sleeper: sleeper)
      do {
        let result = try await drainAvailableWork(mode: .background, pacer: pacer)
        logWorkSlice(result, mode: .background)
        if result.state != .deferred { await afterDrain()(pacer) }
        complete(true)
      } catch is CancellationError {
        Self.log.info("Embedding background task cancelled (expired)")
        complete(false)
      } catch {
        Self.log.caughtError("Embedding background task failed", error)
        complete(false)
      }
    }

    registrationReconciliationOnce.run {
      Task(priority: taskPriority(.background)) {
        await reconcilePersistedDemand()
      }
    }
  }

  // MARK: - Scene Phase

  public func handleScenePhaseChange(to scenePhase: ScenePhase) {
    switch scenePhase {
    case .active:
      Self.log.debug("activated")

      sceneState { state in
        if case .background = state { state = .foreground(UUID()) }
      }
      reconcileForegroundObservation()
      if Container.shared.embeddingWorkDemand().hasWork {
        scheduleDrain()
      }
    case .background:
      Self.log.debug("backgrounded")

      sceneState(.background)
      reconcileForegroundObservation()
      backgroundTaskScheduler.scheduleNext()
    default:
      break
    }
  }

  public func handleThermalPressureChange(to pressure: ThermalPressure) {
    let prior = thermalPressure { current in
      let prior = current
      current = pressure
      return prior
    }
    guard prior.permitsDiscretionaryWork != pressure.permitsDiscretionaryWork else { return }

    guard pressure.permitsDiscretionaryWork else {
      Self.log.info("Suspending embedding work for thermal pressure=\(pressure.rawValue)")
      reconcileForegroundObservation()
      backgroundTaskScheduler.cancelRunningTasks()
      backgroundTaskScheduler.scheduleNext()
      return
    }

    Self.log.info("Resuming embedding work after thermal recovery")
    switch sceneState() {
    case .foreground:
      reconcileForegroundObservation()
      if Container.shared.embeddingWorkDemand().hasWork { scheduleDrain() }
    case .background:
      backgroundTaskScheduler.scheduleNext()
    }
  }

  public func workBecameAvailable() {
    Container.shared.embeddingWorkDemand().markAvailable()

    switch sceneState() {
    case .foreground:
      if thermalPressure().permitsDiscretionaryWork { scheduleDrain() }
    case .background:
      backgroundTaskScheduler.scheduleNext()
    }
  }

  // MARK: - Foreground Observation

  // A feed refresh bumps `contentUpdatedAt` across a burst of episodes while
  // playback ticks write in parallel. `embeddingWorkSignal` ignores the
  // playback-path columns, and this debounce collapses each burst into a single
  // `episodesNeedingEmbeddings` scan once the writes settle — so the heavy
  // three-table join never runs per-commit on the database writer.
  //
  // The duration must stay larger than `contentUpdatedAt`'s timestamp
  // resolution: two content writes within one resolution tick share a MAX, so
  // the second's emission is dropped by the observation's `removeDuplicates`.
  // It is only ever picked up because it lands inside this debounce window of
  // the write that advanced MAX, so the pending drain still re-queries it.
  private let drainDebounce = Debounce(duration: .seconds(5), priority: .background)

  private func reconcileForegroundObservation() {
    foregroundTask { task in
      guard let activation = sceneState().activation,
        thermalPressure().permitsDiscretionaryWork
      else {
        task?.cancel()
        task = nil
        drainDebounce.cancel()
        return
      }
      guard task == nil else { return }
      task = longLivedTasks.run(priority: taskPriority(.background)) {
        var retryDelay: Duration = .seconds(1)
        var hasReceivedEmission = false
        while !Task.isCancelled {
          do {
            for try await _ in observatory.embeddingWorkSignal() {
              guard !Task.isCancelled else { return }
              retryDelay = .seconds(1)
              if hasReceivedEmission {
                workBecameAvailable()
              } else {
                hasReceivedEmission = true
                await contextualEmbedding.requestAndLoadAssetsIfNeeded(
                  activation: activation,
                  permitsPreparation: {
                    sceneState() == .foreground(activation)
                      && thermalPressure().permitsDiscretionaryWork
                  }
                )
                guard !Task.isCancelled else { return }
                scheduleDrain()
              }
            }
          } catch is CancellationError {
            return
          } catch {
            Self.log.caughtError("Foreground embedding observation failed", error)
            try? await sleeper.sleep(for: retryDelay)
            retryDelay = min(retryDelay * 2, .seconds(60))
          }
        }
      }
    }
  }

  private func scheduleDrain(trigger: DrainTrigger = .demand) {
    foregroundTask { _ in
      guard trigger == .ownershipRelease || !Task.isCancelled,
        sceneState().activation != nil,
        thermalPressure().permitsDiscretionaryWork
      else { return }

      drainDebounce {
        guard thermalPressure().permitsDiscretionaryWork else { return }
        do {
          try await contextualEmbedding.assetsLoaded.wait()
          let result = try await drainAvailableWork(mode: .foreground, pacer: nil)
          logWorkSlice(result, mode: .foreground)
          switch result.state {
          case .pending where sceneState().activation != nil:
            scheduleDrain()
          case .empty:
            await afterDrain()(nil)
          case .pending, .deferred:
            break
          }
        } catch is CancellationError {
          // Superseded by a newer trigger or backgrounded mid-drain; the next
          // foreground pass re-queries any remaining work.
        } catch {
          Self.log.caughtError("Foreground embedding drain failed", error)
        }
      }
    }
  }

  private func reconcilePersistedDemand() async {
    let snapshot = Container.shared.embeddingWorkDemand().snapshot()
    do {
      let ids = try await episodeIDsNeedingWork(
        verifiedBefore: snapshot.fullRefreshStartedAt,
        limit: 1
      )
      if ids.isEmpty {
        Container.shared.embeddingWorkDemand().clear(ifUnchanged: snapshot)
      } else {
        Container.shared.embeddingWorkDemand().ensureAvailable()
      }
    } catch {
      Container.shared.embeddingWorkDemand().ensureAvailable()
      Self.log.caughtError("Failed to reconcile persisted embedding demand", error)
    }
    backgroundTaskScheduler.scheduleNext()
  }

  @discardableResult
  private func drainAvailableWork(
    mode: ProcessingMode,
    pacer: BackgroundEmbeddingPacer?
  ) async throws -> DrainResult {
    guard thermalPressure().permitsDiscretionaryWork else {
      throw CancellationError()
    }
    let startedAt = continuousClockNow()
    let acquiredOwnership = drainOwnership { ownership in
      switch ownership {
      case .available:
        ownership = .held
        return true
      case .held:
        if mode == .foreground {
          ownership = .heldWithForegroundRetry
        }
        return false
      case .heldWithForegroundRetry:
        return false
      }
    }
    guard acquiredOwnership else {
      return DrainResult(
        state: .deferred,
        processedCount: 0,
        failedEpisodeCount: 0,
        duration: continuousClockNow() - startedAt
      )
    }
    defer {
      if mode == .background { queueSpeedDiagnostics.logSummary(for: .embeddings) }
      let needsForegroundRetry = drainOwnership { ownership in
        switch ownership {
        case .held:
          ownership = .available
          return false
        case .heldWithForegroundRetry:
          ownership = .available
          return true
        case .available:
          Assert.fatal("Embedding drain ownership released while already available")
        }
      }
      if needsForegroundRetry, sceneState().activation != nil {
        scheduleDrain(trigger: .ownershipRelease)
      }
    }

    let initialSnapshot = Container.shared.embeddingWorkDemand().snapshot()
    let ids = try await episodeIDsNeedingWork(
      verifiedBefore: initialSnapshot.fullRefreshStartedAt,
      limit: Self.workSliceSize
    )
    var clearingSnapshot = initialSnapshot
    var failedEpisodeCount = 0

    if !ids.isEmpty {
      Container.shared.embeddingWorkDemand().ensureAvailable()
      clearingSnapshot = Container.shared.embeddingWorkDemand().snapshot()
      Self.log.info("Processing \(ids.count) episodes for embeddings")
      let result = try await EmbeddingService.upsertEpisodeEmbeddings(
        forIDs: ids,
        embedding: contextualEmbedding,
        pacer: pacer
      )
      failedEpisodeCount = result.failedEpisodeCount
    }

    try Task.checkCancellation()

    if initialSnapshot.requiresFullRefresh {
      let forcedRefreshRemaining = try await episodeIDsNeedingWork(
        verifiedBefore: initialSnapshot.fullRefreshStartedAt,
        limit: 1
      )
      guard forcedRefreshRemaining.isEmpty else {
        Container.shared.embeddingWorkDemand().ensureAvailable()
        return DrainResult(
          state: .pending,
          processedCount: ids.count,
          failedEpisodeCount: failedEpisodeCount,
          duration: continuousClockNow() - startedAt
        )
      }
      Container.shared.embeddingWorkDemand().markPipelineRefreshCompleted()
    }

    let remaining = try await episodeIDsNeedingWork(verifiedBefore: nil, limit: 1)
    guard remaining.isEmpty else {
      Container.shared.embeddingWorkDemand().ensureAvailable()
      return DrainResult(
        state: .pending,
        processedCount: ids.count,
        failedEpisodeCount: failedEpisodeCount,
        duration: continuousClockNow() - startedAt
      )
    }
    guard Container.shared.embeddingWorkDemand().clear(ifUnchanged: clearingSnapshot) else {
      return DrainResult(
        state: .pending,
        processedCount: ids.count,
        failedEpisodeCount: failedEpisodeCount,
        duration: continuousClockNow() - startedAt
      )
    }

    backgroundTaskScheduler.scheduleNext()
    return DrainResult(
      state: .empty,
      processedCount: ids.count,
      failedEpisodeCount: failedEpisodeCount,
      duration: continuousClockNow() - startedAt
    )
  }

  private func logWorkSlice(_ result: DrainResult, mode: ProcessingMode) {
    let message: Logger.Message = """
      event=embeddingWorkSliceCompleted mode=\(mode.rawValue) \
      state=\(result.state.rawValue) processedCount=\(result.processedCount) \
      failedEpisodeCount=\(result.failedEpisodeCount) \
      wallSeconds=\(result.duration.asTimeInterval)
      """
    Self.log.info(message)
  }

  private func episodeIDsNeedingWork(
    verifiedBefore: Date?,
    limit: Int
  ) async throws -> [Episode.ID] {
    let queryStart = continuousClockNow()
    let ids = try await recommendationRepo.episodesNeedingEmbeddings(
      pipelineVersion: EmbeddingPipelineVersion(embeddingRevision: contextualEmbedding.revision),
      verifiedBefore: verifiedBefore,
      limit: limit
    )
    let queryDuration = continuousClockNow() - queryStart
    Self.log.debug(
      "episodesNeedingEmbeddings query took \(queryDuration); found \(ids.count)"
    )
    return ids
  }
}
