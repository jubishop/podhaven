// Copyright Justin Bishop, 2026

import AVFoundation
public import FactoryKit
import Foundation
import Logging
import PodHavenKit
public import SwiftUI
public import Tagged

// MARK: - Container

extension Container {
  public var transcriptionProcessor: Factory<TranscriptionProcessor> {
    Factory(self) { TranscriptionProcessor() }.scope(.cached)
  }
}

// MARK: - TranscriptionProcessor

public struct TranscriptionProcessor: Sendable {
  @DynamicInjected(\.continuousClockNow) private var continuousClockNow
  @DynamicInjected(\.longLivedTasks) private var longLivedTasks
  @DynamicInjected(\.notificationObserver) private var notificationObserver
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.taskPriority) private var taskPriority
  @DynamicInjected(\.transcriptionQueue) private var transcriptionQueue
  @DynamicInjected(\.transcriptionWorker) private var transcriptionWorker

  private static let log = Log.as(LogSubsystem.Transcription.processor)

  private static let backgroundTaskIdentifier = "\(AppInfo.bundleIdentifier).transcription"

  private let backgroundTaskScheduler: BackgroundTaskScheduler
  private let foregroundDrain = ThreadSafe(ForegroundDrain.idle)

  private let activeTranscription = ThreadSafe<ActiveTranscription?>(nil)

  public var isTranscribing: Bool { activeTranscription() != nil }
  private let deletionBarrier = ThreadSafe<AsyncLatch<Void>?>(nil)
  private let deletionLock = ThreadLock()
  private let mediaServicesState = ThreadSafe(MediaServicesState.available)

  private let foregroundState = ThreadSafe(ForegroundState.background)
  private let thermalPressure = ThreadSafe(ThermalPressure.nominal)

  fileprivate init() {
    let queue = Container.shared.transcriptionQueue()
    backgroundTaskScheduler = BackgroundTaskScheduler(
      identifier: Self.backgroundTaskIdentifier,
      cadence: .minutes(1),
      taskType: .processing(requiresNetworkConnectivity: false),
      executionPriority: .background,
      schedulingMode: .onDemand { !queue.episodeIDs.isEmpty },
      expirationBehavior: .awaitCancellation
    )
  }

  // MARK: - Background Task

  public func register() {
    #if os(iOS)
    observeMediaServices()
    #endif
    backgroundTaskScheduler.register { complete in
      let runID = UUID().uuidString
      let startedAt = continuousClockNow()
      Self.log.info(
        """
        transcriptionTelemetry event=backgroundRunStarted runID=\(runID) \
        queuedEpisodes=\(transcriptionQueue.episodeIDs.count)
        """
      )
      guard thermalPressure().permitsDiscretionaryWork else {
        Self.log.info(
          "transcriptionTelemetry event=backgroundRunThermallyDeferred runID=\(runID)"
        )
        complete(true)
        return
      }
      do {
        try await drain(.background, runID: runID)
      } catch is CancellationError {
        if case .background = foregroundState(), let foregroundTask = stop() {
          await foregroundTask.value
        }
        Self.log.info(
          """
          transcriptionTelemetry event=backgroundRunExpired runID=\(runID) \
          wallSeconds=\((continuousClockNow() - startedAt).asTimeInterval) \
          remainingEpisodes=\(transcriptionQueue.episodeIDs.count)
          """
        )
        complete(false)
        return
      } catch {
        Self.log.caughtError(
          """
          transcriptionTelemetry event=backgroundRunFailed runID=\(runID) \
          wallSeconds=\((continuousClockNow() - startedAt).asTimeInterval) \
          remainingEpisodes=\(transcriptionQueue.episodeIDs.count)
          """,
          error
        )
        complete(false)
        return
      }
      backgroundTaskScheduler.scheduleNext()
      Self.log.info(
        """
        transcriptionTelemetry event=backgroundRunCompleted runID=\(runID) \
        wallSeconds=\((continuousClockNow() - startedAt).asTimeInterval) \
        remainingEpisodes=\(transcriptionQueue.episodeIDs.count)
        """
      )
      complete(true)
    }

    let queue = transcriptionQueue
    let scheduler = backgroundTaskScheduler
    Task {
      await queue.waitUntilLoaded()
      scheduler.scheduleNext()
    }
  }

  #if os(iOS)
  private func observeMediaServices() {
    let activeTranscription = activeTranscription
    let mediaServicesState = mediaServicesState
    let interruptActiveTranscription:
      @Sendable () -> (episodeID: Episode.ID, task: Task<Void, any Error>)? =
        {
          activeTranscription {
            active -> (episodeID: Episode.ID, task: Task<Void, any Error>)? in
            guard var current = active, current.interruption.isNone else {
              return nil
            }
            current.interruption = .mediaServicesReset
            active = current
            return (current.episodeID, current.task)
          }
        }

    notificationObserver.observe(
      AVAudioSession.mediaServicesWereLostNotification
    ) { _ in
      mediaServicesState { state in
        guard case .available = state else { return }
        state = .lost(AsyncLatch<Void>())
      }
      guard let interruption = interruptActiveTranscription() else { return }
      Self.log.notice(
        "Retaining active transcription \(interruption.episodeID) while media services restart"
      )
      interruption.task.cancel()
    }

    notificationObserver.observe(
      AVAudioSession.mediaServicesWereResetNotification
    ) { _ in
      let resumeLatch = mediaServicesState { state -> AsyncLatch<Void>? in
        guard case .lost(let latch) = state else { return nil }
        state = .available
        return latch
      }
      if let resumeLatch {
        Self.log.notice("Media services reset; resuming retained transcription work")
        resumeLatch.open()
      }

      let reset = interruptActiveTranscription()
      guard let reset else { return }
      Self.log.notice(
        "Rebuilding active transcription \(reset.episodeID) after media services reset"
      )
      reset.task.cancel()
    }
  }
  #endif

  // MARK: - Scene Phase

  public func handleScenePhaseChange(to scenePhase: ScenePhase) {
    switch scenePhase {
    case .active:
      Self.log.debug("activated")
      foregroundState(.active)
      if thermalPressure().permitsDiscretionaryWork { start() }
    case .background:
      Self.log.debug("backgrounded")
      foregroundState(.background)
      if transcriptionQueue.progress.isEmpty {
        stop()
      }
      backgroundTaskScheduler.scheduleNext()
    default:
      break
    }
  }

  package func handleThermalPressureChange(to pressure: ThermalPressure) {
    let prior = thermalPressure { current in
      let prior = current
      current = pressure
      return prior
    }
    guard prior.permitsDiscretionaryWork != pressure.permitsDiscretionaryWork else { return }

    guard pressure.permitsDiscretionaryWork else {
      Self.log.info("Suspending transcription work for thermal pressure=\(pressure.rawValue)")
      let activeTask = activeTranscription { active -> Task<Void, any Error>? in
        guard var current = active, current.interruption.isNone else { return nil }
        current.interruption = .thermalPressure
        active = current
        return current.task
      }
      activeTask?.cancel()
      stop()
      backgroundTaskScheduler.cancelRunningTasks()
      backgroundTaskScheduler.scheduleNext()
      return
    }

    Self.log.info("Resuming transcription work after thermal recovery")
    if case .active = foregroundState() { start() }
    backgroundTaskScheduler.scheduleNext()
  }

  // MARK: - Queue Mutations

  public func enqueue(_ episodeID: Episode.ID) async throws {
    try await enqueue([episodeID])
  }

  public func enqueue(_ episodeIDs: [Episode.ID]) async throws {
    try await transcriptionQueue.enqueue(episodeIDs)
    backgroundTaskScheduler.scheduleNext()
  }

  public func enqueuePublisherReplacement(_ episodeID: Episode.ID) async throws {
    try await transcriptionQueue.enqueueReplacement(episodeID)
    let activeTask = activeTranscription { active -> Task<Void, any Error>? in
      guard
        var current = active,
        current.episodeID == episodeID,
        current.workMode != .onDeviceReplacement,
        current.interruption.isNone
      else {
        return nil
      }
      current.interruption = .replacementRequest
      active = current
      return current.task
    }
    activeTask?.cancel()
    backgroundTaskScheduler.scheduleNext()
  }

  @discardableResult
  package func storePublisherTranscript(
    _ imported: PublisherTranscriptImport,
    for episodeID: Episode.ID,
    expectedReferences: [PublisherTranscriptReference]
  ) async throws -> Bool {
    let stored = try await repo.storePublisherTranscriptIfDemandCurrent(
      episodeID,
      imported: imported,
      expectedReferences: expectedReferences
    )
    guard stored else { return false }

    let activeTask = activeTranscription { active -> Task<Void, any Error>? in
      guard
        var current = active,
        current.episodeID == episodeID,
        current.workMode == .publisherPreferred,
        current.interruption.isNone
      else {
        return nil
      }
      current.interruption = .publisherTranscript
      active = current
      return current.task
    }
    if let activeTask {
      Self.log.info("Cancelling redundant on-device transcription \(episodeID)")
      activeTask.cancel()
      switch await activeTask.result {
      case .success, .failure:
        break
      }
    }

    do {
      let removedPublisherWork = try await transcriptionQueue.remove(
        episodeID,
        ifMode: .publisherPreferred
      )
      if !removedPublisherWork {
        Self.log.debug(
          "Preserved newer transcription work after publisher import \(episodeID)"
        )
      }
    } catch {
      Self.log.caughtError(
        "Failed to reconcile publisher-transcribed episode \(episodeID)",
        error
      )
      backgroundTaskScheduler.scheduleNext()
    }
    if transcriptionQueue.episodeIDs.isEmpty {
      backgroundTaskScheduler.scheduleNext()
    }
    Self.log.info("Stored publisher transcript for episode \(episodeID)")
    return true
  }

  public func reconcileDeletion<Result: Sendable>(
    resolvingEpisodeIDs: () async throws -> Set<Episode.ID>,
    perform deletion: () async throws -> Result
  ) async throws -> Result {
    try await deletionLock.waitForClaim()
    defer { deletionLock.release() }

    let barrier = AsyncLatch<Void>()
    deletionBarrier(barrier)
    defer {
      barrier.open()
      deletionBarrier { current in
        if current === barrier {
          current = nil
        }
      }
    }

    let result = try await transcriptionQueue.reconcileDeletion(
      resolvingEpisodeIDs: resolvingEpisodeIDs,
      prepare: { deletingEpisodeIDs in
        let activeTask = activeTranscription {
          active -> (episodeID: Episode.ID, task: Task<Void, any Error>)? in
          guard var current = active, deletingEpisodeIDs.contains(current.episodeID) else {
            return nil
          }
          if current.interruption.isNone {
            current.interruption = .deletion(barrier)
            active = current
          }
          return (episodeID: current.episodeID, task: current.task)
        }
        guard let activeTask else { return }

        Self.log.info("Requested deletion of active transcription \(activeTask.episodeID)")
        activeTask.task.cancel()
        switch await activeTask.task.result {
        case .success, .failure:
          break
        }
      },
      perform: deletion
    )
    if transcriptionQueue.episodeIDs.isEmpty {
      backgroundTaskScheduler.scheduleNext()
    }
    return result
  }

  // MARK: - User Interruption

  public func pause(_ episodeID: Episode.ID) async throws {
    guard try await transcriptionQueue.beginPausing(episodeID) else { return }

    let activeTask = activeTranscription { active -> Task<Void, any Error>? in
      guard var current = active, current.episodeID == episodeID else {
        return nil
      }
      guard current.interruption.isNone else { return nil }
      current.interruption = .pause
      active = current
      return current.task
    }

    if let activeTask {
      Self.log.info("Requested pause of active transcription \(episodeID)")
      activeTask.cancel()
    } else {
      transcriptionQueue.finishPausing(episodeID)
      Self.log.info(
        """
        Removed waiting transcription \(episodeID); \
        remainingEpisodes=\(transcriptionQueue.episodeIDs.count)
        """
      )
    }

    if transcriptionQueue.episodeIDs.isEmpty {
      backgroundTaskScheduler.scheduleNext()
    }
  }

  public func discardProgress(for episodeID: Episode.ID) async throws {
    guard try await transcriptionQueue.beginDiscarding(episodeID) else {
      return
    }

    let activeTask = activeTranscription { active -> Task<Void, any Error>? in
      guard var current = active, current.episodeID == episodeID else {
        return nil
      }
      current.interruption = .discard
      active = current
      return current.task
    }

    if let activeTask {
      Self.log.info(
        "Requested progress discard for active transcription \(episodeID)"
      )
      activeTask.cancel()
    } else {
      Self.log.info("Requested saved transcription progress discard \(episodeID)")
      await Self.deleteCheckpoint(for: episodeID, using: repo)
      transcriptionQueue.finishDiscarding(episodeID)
    }

    if transcriptionQueue.episodeIDs.isEmpty {
      backgroundTaskScheduler.scheduleNext()
    }
  }

  // MARK: - User Reordering

  @discardableResult
  public func reorder(_ orderedEpisodeIDs: [Episode.ID]) async throws -> Bool {
    guard try await transcriptionQueue.reorder(orderedEpisodeIDs) else {
      return false
    }

    let activeTask = activeTranscription { active -> Task<Void, any Error>? in
      guard
        var current = active,
        current.interruption.isNone,
        orderedEpisodeIDs.first != current.episodeID
      else {
        return nil
      }
      current.interruption = .requeue
      active = current
      return current.task
    }

    if let activeTask {
      Self.log.info("Pausing active transcription after queue reorder")
      activeTask.cancel()
    }
    return true
  }

  private static func deleteCheckpoint(
    for episodeID: Episode.ID,
    using repo: any Databasing
  ) async {
    do {
      try await repo.deleteTranscriptionCheckpoint(for: episodeID)
    } catch {
      Self.log.caughtError(
        "Failed to delete transcription checkpoint for \(episodeID)",
        error
      )
    }
  }

  // MARK: - Loop

  private func start() {
    guard thermalPressure().permitsDiscretionaryWork else { return }
    foregroundDrain { state in
      guard case .idle = state else { return }
      let task = longLivedTasks.run(priority: taskPriority(.background)) {
        defer { foregroundTaskFinished() }
        do {
          try await drain(.foreground, runID: UUID().uuidString)
        } catch is CancellationError {
          return
        } catch {
          Self.log.caughtError("Foreground transcription drain failed", error)
        }
      }
      state = .running(task)
    }
  }

  @discardableResult
  private func stop() -> Task<Void, Never>? {
    let task = foregroundDrain { state in
      if let task = state.task { state = .stopping(task) }
      return state.task
    }
    task?.cancel()
    return task
  }

  private func foregroundTaskFinished() {
    let stopped = foregroundDrain { state in
      defer { state = .idle }
      return state.isStopping
    }
    // A drain cancelled without stop(), as when its long-lived tasks are released, stays ended.
    guard stopped || !Task.isCancelled else { return }
    if case .active = foregroundState(), thermalPressure().permitsDiscretionaryWork {
      start()
    }
  }

  private func drain(_ mode: TranscriptionLogContext.Mode, runID: String) async throws {
    try await transcriptionQueue.withWorkStream { stream in
      if case .background = mode, transcriptionQueue.episodeIDs.isEmpty {
        return
      }

      for await episodeID in stream {
        processingHead: while true {
          try Task.checkCancellation()
          guard thermalPressure().permitsDiscretionaryWork else {
            throw CancellationError()
          }
          if case .foreground = mode, case .background = foregroundState() {
            return
          }
          if case .lost(let resumeLatch) = mediaServicesState() {
            try await resumeLatch.wait()
            try Task.checkCancellation()
            if case .foreground = mode, case .background = foregroundState() {
              return
            }
          }
          let outcome = try await processHead(
            episodeID,
            logContext: TranscriptionLogContext(
              runID: runID,
              mode: mode,
              episodeID: episodeID
            )
          )
          switch outcome {
          case .restart:
            guard transcriptionQueue.episodeIDs.first == episodeID else {
              break processingHead
            }
            continue processingHead
          case .retained:
            if case .background = mode {
              return
            }
            break processingHead
          case .advanced:
            break processingHead
          }
        }
        if case .foreground = mode, case .background = foregroundState() {
          return
        }
        if case .background = mode, transcriptionQueue.episodeIDs.isEmpty {
          return
        }
      }

      try Task.checkCancellation()
    }
  }

  private func processHead(
    _ episodeID: Episode.ID,
    logContext: TranscriptionLogContext
  ) async throws -> HeadProcessingOutcome {
    if let barrier = deletionBarrier() {
      try await barrier.wait()
    }
    guard let work = transcriptionQueue.work(for: episodeID) else {
      return .advanced
    }

    let startedAt = continuousClockNow()
    let startLatch = AsyncLatch<Void>()
    let task = Task {
      try await startLatch.wait()
      try Task.checkCancellation()
      try await transcriptionWorker.process(work, logContext: logContext)
    }
    let token = UUID()
    let shouldStart = activeTranscription { active in
      guard
        transcriptionQueue.episodeIDs.first == episodeID,
        transcriptionQueue.work(for: episodeID) == work
      else { return false }
      guard case .available = mediaServicesState() else { return false }
      if let active {
        Assert.fatal(
          """
          Cannot start transcription \(episodeID) while \(active.episodeID) is active
          """
        )
      }
      active = ActiveTranscription(
        token: token,
        episodeID: episodeID,
        workMode: work.mode,
        task: task
      )
      return true
    }
    guard shouldStart else {
      task.cancel()
      startLatch.open()
      do {
        try await task.value
      } catch is CancellationError {
        try Task.checkCancellation()
      } catch {
        Self.log.caughtError("Discarded stale transcription task for \(episodeID)", error)
      }
      return transcriptionQueue.episodeIDs.first == episodeID
        ? .restart
        : .advanced
    }

    Self.log.info(
      """
      transcriptionTelemetry event=episodeStarted \(logContext.fields) \
      queuedEpisodes=\(transcriptionQueue.episodeIDs.count)
      """
    )
    startLatch.open()
    do {
      try await withTaskCancellationHandler {
        try await task.value
        try Task.checkCancellation()
      } onCancel: {
        task.cancel()
      }
    } catch {
      let errorIsCancellation = error is CancellationError
      let result = activeTranscription { active in
        guard let current = active, current.token == token else {
          Assert.fatal("Lost ownership of active transcription \(episodeID)")
        }
        let interruption: ActiveTranscription.Interruption
        if current.interruption.isNone,
          case .lost = mediaServicesState()
        {
          interruption = .mediaServicesReset
        } else {
          interruption = current.interruption
        }
        let executionCancelled = errorIsCancellation || Task.isCancelled
        let liveProgress = transcriptionQueue.progress[episodeID] ?? 0
        active = nil
        return (
          interruption: interruption,
          executionCancelled: executionCancelled,
          liveProgress: liveProgress
        )
      }

      if let queueMutationFailure = error as? QueueMutationFailure {
        Self.log.caughtError(
          """
          transcriptionTelemetry event=queueMutationFailed \(logContext.fields) \
          operation=\(queueMutationFailure.operation.rawValue) \
          remainingEpisodes=\(transcriptionQueue.episodeIDs.count)
          """,
          queueMutationFailure
        )
        if result.interruption.isNone {
          transcriptionQueue.clearProgress(for: episodeID)
          backgroundTaskScheduler.scheduleNext()
          return .retained
        }
      }
      if error is TranscriptionWorkModeChanged, result.interruption.isNone {
        transcriptionQueue.clearProgress(for: episodeID)
        return .restart
      }

      if result.interruption.isNone, !result.executionCancelled {
        Self.log.caughtError(
          """
          transcriptionTelemetry event=episodeFailed \(logContext.fields) \
          wallSeconds=\((continuousClockNow() - startedAt).asTimeInterval) \
          liveProgress=\(result.liveProgress)
          """,
          error
        )
        do {
          guard try await transcriptionQueue.fail(episodeID, ifMode: work.mode)
          else {
            transcriptionQueue.clearProgress(for: episodeID)
            return .restart
          }
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          Self.log.caughtError(
            "Failed to persist failed transcription \(episodeID); retained queued work",
            error
          )
          transcriptionQueue.clearProgress(for: episodeID)
          backgroundTaskScheduler.scheduleNext()
          return .retained
        }
        if transcriptionQueue.episodeIDs.isEmpty {
          backgroundTaskScheduler.scheduleNext()
        }
        return .advanced
      }

      switch result.interruption {
      case .pause:
        transcriptionQueue.finishPausing(episodeID)
      case .discard, .requeue, .mediaServicesReset, .publisherTranscript,
        .replacementRequest, .thermalPressure, .none:
        transcriptionQueue.clearProgress(for: episodeID)
      case .deletion(let barrier):
        try await barrier.wait()
      }

      if !result.interruption.isNone || result.executionCancelled {
        let source =
          switch result.interruption {
          case .pause: "pause"
          case .discard: "discard"
          case .requeue: "requeue"
          case .deletion: "deletion"
          case .mediaServicesReset: "mediaServicesReset"
          case .publisherTranscript: "publisherTranscript"
          case .replacementRequest: "replacementRequest"
          case .thermalPressure: "thermalPressure"
          case .none: "execution"
          }
        Self.log.info(
          """
          transcriptionTelemetry event=episodeCancelled \(logContext.fields) \
          cancellationSource=\(source) \
          wallSeconds=\((continuousClockNow() - startedAt).asTimeInterval) \
          liveProgress=\(result.liveProgress)
          """
        )
        if case .discard = result.interruption {
          await Self.deleteCheckpoint(for: episodeID, using: repo)
          transcriptionQueue.finishDiscarding(episodeID)
        }
        if transcriptionQueue.episodeIDs.isEmpty {
          backgroundTaskScheduler.scheduleNext()
        }
        if Task.isCancelled || result.interruption.isNone {
          throw CancellationError()
        }
        if case .mediaServicesReset = result.interruption {
          return .restart
        }
        if case .replacementRequest = result.interruption {
          return .restart
        }
        return .advanced
      }
    }

    let completionInterruption = activeTranscription { active in
      guard let current = active, current.token == token else {
        Assert.fatal("Lost ownership of completed transcription \(episodeID)")
      }
      active = nil
      return current.interruption
    }
    switch completionInterruption {
    case .pause:
      transcriptionQueue.finishPausing(episodeID)
    case .discard:
      transcriptionQueue.finishDiscarding(episodeID)
    case .requeue:
      transcriptionQueue.clearProgress(for: episodeID)
    case .deletion(let barrier):
      try await barrier.wait()
    case .mediaServicesReset:
      transcriptionQueue.clearProgress(for: episodeID)
    case .publisherTranscript:
      transcriptionQueue.clearProgress(for: episodeID)
    case .replacementRequest:
      transcriptionQueue.clearProgress(for: episodeID)
    case .thermalPressure:
      transcriptionQueue.clearProgress(for: episodeID)
    case .none:
      break
    }
    Self.log.info(
      """
      transcriptionTelemetry event=episodeFinished \(logContext.fields) \
      wallSeconds=\((continuousClockNow() - startedAt).asTimeInterval) \
      remainingEpisodes=\(transcriptionQueue.episodeIDs.count)
      """
    )
    if transcriptionQueue.episodeIDs.isEmpty {
      backgroundTaskScheduler.scheduleNext()
    }
    return .advanced
  }
}
